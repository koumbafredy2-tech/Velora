// Sert la vidéo tuto par morceaux (« Range »), pour qu'on puisse avancer dans la vidéo
// et que Safari (iPhone) accepte de la lire : Cloudflare Pages ne le fait pas tout seul.
// La vidéo est rangée dans /tuto/<dossier>/00.bin, 01.bin… (1 Mio chacun).
const MORCEAU = 1048576;
const VIDEOS = {
  'velora-tuto-v1.mp4': { dossier: '/tuto/velora-tuto-v1', taille: 5256145 }
};

// null : tout le fichier ; false : plage impossible ; sinon [début, fin] inclus
function lirePlage(entete, taille) {
  const m = /^bytes=(\d*)-(\d*)$/.exec((entete || '').trim());
  if (!m || (!m[1] && !m[2])) return null;
  if (!m[1]) return Number(m[2]) ? [Math.max(0, taille - Number(m[2])), taille - 1] : false;
  const debut = Number(m[1]);
  const fin = m[2] ? Math.min(Number(m[2]), taille - 1) : taille - 1;
  if (debut >= taille) return false;
  return fin < debut ? null : [debut, fin];
}

async function lireVideo(request, env, ctx) {
  const url = new URL(request.url);
  const video = VIDEOS[url.pathname.slice('/video/'.length)];
  if (!video) return new Response('Vidéo introuvable', { status: 404, headers: { 'cache-control': 'no-store' } });
  if (request.method !== 'GET' && request.method !== 'HEAD') return new Response(null, { status: 405, headers: { allow: 'GET, HEAD' } });

  const { dossier, taille } = video;
  const entetes = {
    'content-type': 'video/mp4',
    'content-disposition': 'inline',
    'accept-ranges': 'bytes',
    'cache-control': 'public, max-age=2592000',
    'etag': '"' + dossier.split('/').pop() + '-' + taille + '"'
  };
  const plage = lirePlage(request.headers.get('range'), taille);
  if (plage === false) return new Response(null, { status: 416, headers: { 'content-range': 'bytes */' + taille } });
  const [debut, fin] = plage || [0, taille - 1];
  const statut = plage ? 206 : 200;
  if (plage) entetes['content-range'] = 'bytes ' + debut + '-' + fin + '/' + taille;
  if (request.method === 'HEAD') return new Response(null, { status: statut, headers: { ...entetes, 'content-length': String(fin - debut + 1) } });

  const premier = Math.floor(debut / MORCEAU), dernier = Math.floor(fin / MORCEAU);
  const lire = async (i) => {
    const r = await env.ASSETS.fetch(new URL(dossier + '/' + String(i).padStart(2, '0') + '.bin', url));
    if (!r.ok || (r.headers.get('content-type') || '').includes('text/html')) throw new Error('Morceau absent');
    return r;
  };
  let tete;
  try { tete = await lire(premier); }
  catch (e) { return new Response('Vidéo indisponible', { status: 502, headers: { 'cache-control': 'no-store' } }); }

  // On envoie les morceaux l'un après l'autre, au rythme du téléphone.
  const { readable, writable } = new FixedLengthStream(fin - debut + 1);
  const envoyer = async () => {
    for (let i = premier; i <= dernier; i++) {
      const r = i === premier ? tete : await lire(i);
      const a = i === premier ? debut - i * MORCEAU : 0;
      const longueur = Math.min(MORCEAU, taille - i * MORCEAU);
      const b = i === dernier ? fin - i * MORCEAU + 1 : longueur;
      if (a === 0 && b === longueur) {
        await r.body.pipeTo(writable, { preventClose: true });
      } else {
        const octets = new Uint8Array(await r.arrayBuffer(), a, b - a);
        const w = writable.getWriter();
        await w.write(octets);
        w.releaseLock();
      }
    }
    await writable.close();
  };
  ctx.waitUntil(envoyer().catch((e) => writable.abort(e).catch(() => {})));
  return new Response(readable, { status: statut, headers: entetes });
}

export const onRequest = (ctx) => lireVideo(ctx.request, ctx.env, ctx);
