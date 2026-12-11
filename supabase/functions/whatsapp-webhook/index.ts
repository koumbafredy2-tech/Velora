// Webhook WhatsApp Cloud API (Meta) pour Velora.
// La commerçante envoie « Code Velora : 123456 » au numéro WhatsApp de Velora.
// Cette fonction reçoit le message, vérifie qu'il vient bien de Meta, confirme le code
// dans la base (public.wa_confirm_code) et répond sur WhatsApp (réponse gratuite : c'est elle qui a écrit).
//
// Secrets à créer dans Supabase (Edge Functions > Secrets) :
//   WA_VERIFY_TOKEN     mot choisi librement, le même que dans Meta > Webhooks
//   WA_APP_SECRET       « Clé secrète » de l'application Meta (Paramètres > Général)
//   WA_ACCESS_TOKEN     jeton d'accès permanent (utilisateur système) pour envoyer les réponses
//   WA_PHONE_NUMBER_ID  identifiant du numéro Velora dans Meta (WhatsApp > Configuration de l'API)
// SUPABASE_URL et SUPABASE_SERVICE_ROLE_KEY sont fournis automatiquement par Supabase.

const GRAPH = "https://graph.facebook.com/v23.0";

const REPLIES: Record<string, string> = {
  ok: "✅ Votre numéro est vérifié. Retournez sur Velora, la page se met à jour toute seule.",
  wrong_number:
    "Ce code a été demandé pour un autre numéro WhatsApp. Envoyez-le depuis le numéro saisi sur Velora.",
  invalid:
    "Ce code n'est plus valable (il dure 15 minutes). Demandez-en un nouveau sur Velora.",
};

async function hmacHex(secret: string, body: string): Promise<string> {
  const key = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const sig = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(body));
  return Array.from(new Uint8Array(sig), (b) => b.toString(16).padStart(2, "0")).join("");
}

function sameText(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

async function confirmCode(code: string, from: string): Promise<string> {
  const url = Deno.env.get("SUPABASE_URL")!;
  const key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  const res = await fetch(`${url}/rest/v1/rpc/wa_confirm_code`, {
    method: "POST",
    headers: { apikey: key, Authorization: `Bearer ${key}`, "Content-Type": "application/json" },
    body: JSON.stringify({ p_code: code, p_from: from }),
  });
  if (!res.ok) {
    console.error("wa_confirm_code", res.status, await res.text());
    return "error";
  }
  return String(await res.json());
}

async function reply(to: string, text: string) {
  const token = Deno.env.get("WA_ACCESS_TOKEN");
  const phoneId = Deno.env.get("WA_PHONE_NUMBER_ID");
  if (!token || !phoneId) return;
  const res = await fetch(`${GRAPH}/${phoneId}/messages`, {
    method: "POST",
    headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
    body: JSON.stringify({ messaging_product: "whatsapp", to, type: "text", text: { body: text } }),
  });
  if (!res.ok) console.error("reply", res.status, await res.text());
}

Deno.serve(async (req: Request) => {
  const url = new URL(req.url);

  // Vérification du webhook par Meta (une seule fois, à la configuration).
  if (req.method === "GET") {
    const ok = url.searchParams.get("hub.mode") === "subscribe" &&
      url.searchParams.get("hub.verify_token") === Deno.env.get("WA_VERIFY_TOKEN");
    return ok
      ? new Response(url.searchParams.get("hub.challenge") ?? "", { status: 200 })
      : new Response("Forbidden", { status: 403 });
  }
  if (req.method !== "POST") return new Response("Method not allowed", { status: 405 });

  const raw = await req.text();
  const secret = Deno.env.get("WA_APP_SECRET") ?? "";
  const given = (req.headers.get("x-hub-signature-256") ?? "").replace(/^sha256=/, "");
  if (!secret || !given || !sameText(given, await hmacHex(secret, raw))) {
    return new Response("Bad signature", { status: 401 });
  }

  let payload: any;
  try {
    payload = JSON.parse(raw);
  } catch {
    return new Response("ok", { status: 200 });
  }

  for (const entry of payload?.entry ?? []) {
    for (const change of entry?.changes ?? []) {
      for (const msg of change?.value?.messages ?? []) {
        const from = String(msg?.from ?? "");
        const body = String(msg?.text?.body ?? "");
        const m = body.match(/(?:^|\D)(\d{6})(?:\D|$)/);
        if (!from || !m) continue; // message sans code : on laisse Fredy répondre lui-même
        const result = await confirmCode(m[1], from);
        if (REPLIES[result]) await reply(from, REPLIES[result]);
      }
    }
  }
  // Toujours 200, sinon Meta renvoie le message en boucle.
  return new Response("ok", { status: 200 });
});
