-- Vérification du numéro WhatsApp par code, méthode gratuite :
-- le site affiche un code à 6 chiffres, la commerçante l'envoie sur WhatsApp au numéro Velora,
-- la fonction « whatsapp-webhook » reçoit le message et confirme que le code vient bien de ce numéro.
-- Sert à deux choses :
--   1) l'essai gratuit de 15 jours n'est donné qu'à un numéro vérifié (toujours une seule fois par numéro) ;
--   2) une commerçante qui change de téléphone récupère sa boutique en vérifiant son numéro.
-- À appliquer sur le projet Supabase « Volora » APRÈS avoir branché le numéro Velora chez Meta
-- et déployé la fonction « whatsapp-webhook », et en même temps que la mise à jour du site.
-- Ne change pas les règles d'accès (RLS) existantes.

create extension if not exists pgcrypto with schema extensions;

-- 1) Codes demandés par un téléphone (identifié par l'empreinte de sa clé) pour un numéro.
create table if not exists private.wa_codes (
  code text primary key,
  key_hash text not null,
  wa_key text not null,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null,
  verified_at timestamptz
);
create index if not exists wa_codes_key_hash_idx on private.wa_codes (key_hash, created_at);
revoke all on private.wa_codes from public, anon, authenticated;

-- 2) Preuves : « ce téléphone a prouvé qu'il possède ce numéro WhatsApp ».
create table if not exists private.wa_proofs (
  key_hash text not null,
  wa_key text not null,
  verified_at timestamptz not null default now(),
  primary key (key_hash, wa_key)
);
revoke all on private.wa_proofs from public, anon, authenticated;

-- Vrai si la clé k a prouvé posséder le numéro w.
create or replace function private.key_proves_wa(k text, w text)
returns boolean language sql stable security definer set search_path = public, private as $$
  select k is not null and w is not null and exists (
    select 1 from private.wa_proofs where key_hash = private.key_hash(k) and wa_key = w
  )
$$;
revoke all on function private.key_proves_wa(text, text) from public;
grant execute on function private.key_proves_wa(text, text) to anon, authenticated;

-- 3) Le site demande un code pour un numéro. Valable 15 minutes, 6 demandes par heure au plus.
create or replace function public.wa_start_code(p_whatsapp text)
returns text language plpgsql security definer set search_path = public, private, extensions as $$
DECLARE
  k text := private.request_key();
  w text := public.normalize_wa(p_whatsapp);
  h text;
  c text;
  b bytea;
BEGIN
  IF k IS NULL THEN RAISE EXCEPTION 'NO_KEY'; END IF;
  IF w IS NULL OR length(w) < 7 OR length(w) > 15 THEN RAISE EXCEPTION 'BAD_NUMBER'; END IF;
  h := private.key_hash(k);
  IF (SELECT count(*) FROM private.wa_codes WHERE key_hash = h AND created_at > now() - interval '1 hour') >= 6 THEN
    RAISE EXCEPTION 'TOO_MANY';
  END IF;
  DELETE FROM private.wa_codes WHERE expires_at < now() - interval '1 day';
  LOOP
    b := gen_random_bytes(3);
    c := lpad((((get_byte(b, 0) << 16) | (get_byte(b, 1) << 8) | get_byte(b, 2)) % 1000000)::text, 6, '0');
    BEGIN
      INSERT INTO private.wa_codes (code, key_hash, wa_key, expires_at)
      VALUES (c, h, w, now() + interval '15 minutes');
      EXIT;
    EXCEPTION WHEN unique_violation THEN
      -- code déjà pris : on en tire un autre
    END;
  END LOOP;
  RETURN c;
END;
$$;
revoke all on function public.wa_start_code(text) from public;
grant execute on function public.wa_start_code(text) to anon, authenticated;

-- 4) Le site demande où en est son code : pending, verified, expired ou unknown.
create or replace function public.wa_code_status(p_code text)
returns text language sql stable security definer set search_path = public, private as $$
  select coalesce((
    select case when verified_at is not null then 'verified'
                when expires_at < now() then 'expired'
                else 'pending' end
    from private.wa_codes
    where code = p_code and key_hash = private.key_hash(private.request_key())
  ), 'unknown')
$$;
revoke all on function public.wa_code_status(text) from public;
grant execute on function public.wa_code_status(text) to anon, authenticated;

-- 5) Appelée seulement par la fonction whatsapp-webhook (clé service) quand un message arrive.
--    Renvoie ok, wrong_number (code demandé pour un autre numéro) ou invalid.
create or replace function public.wa_confirm_code(p_code text, p_from text)
returns text language plpgsql security definer set search_path = public, private as $$
DECLARE
  w text := public.normalize_wa(p_from);
  r record;
BEGIN
  SELECT * INTO r FROM private.wa_codes WHERE code = p_code AND expires_at > now();
  IF NOT FOUND THEN RETURN 'invalid'; END IF;
  IF r.wa_key IS DISTINCT FROM w THEN RETURN 'wrong_number'; END IF;
  IF r.verified_at IS NULL THEN
    UPDATE private.wa_codes SET verified_at = now() WHERE code = p_code;
  END IF;
  INSERT INTO private.wa_proofs (key_hash, wa_key) VALUES (r.key_hash, w)
  ON CONFLICT (key_hash, wa_key) DO UPDATE SET verified_at = now();
  RETURN 'ok';
END;
$$;
revoke all on function public.wa_confirm_code(text, text) from public, anon, authenticated;
grant execute on function public.wa_confirm_code(text, text) to service_role;

-- 6) Après vérification : démarre l'essai de 15 jours d'une boutique qui n'en a pas encore.
--    Si le numéro a déjà eu son essai, renvoie l'ancienne date (déjà passée) comme avant.
create or replace function public.wa_activate_trial(p_shop_id text)
returns timestamptz language plpgsql security definer set search_path = public, private as $$
DECLARE
  s record;
  w text;
  ends timestamptz;
BEGIN
  IF NOT private.owns_shop(p_shop_id) THEN RETURN NULL; END IF;
  SELECT * INTO s FROM public.shops WHERE id = p_shop_id;
  IF NOT FOUND THEN RETURN NULL; END IF;
  IF s.trial_ends_at IS NOT NULL THEN RETURN s.trial_ends_at; END IF;
  w := public.normalize_wa(s.whatsapp);
  IF NOT private.key_proves_wa(private.request_key(), w) THEN RETURN NULL; END IF;
  ends := private.trial_for_new_shop(w, p_shop_id);
  UPDATE public.shops SET trial_ends_at = ends WHERE id = p_shop_id;
  RETURN ends;
END;
$$;
revoke all on function public.wa_activate_trial(text) from public;
grant execute on function public.wa_activate_trial(text) to anon, authenticated;

-- 7) Nouveau téléphone : ce téléphone devient propriétaire des boutiques de ce numéro
--    s'il l'a vérifié dans la dernière heure. L'ancien téléphone perd la main.
create or replace function public.wa_recover_shops()
returns setof text language plpgsql security definer set search_path = public, private as $$
DECLARE
  k text := private.request_key();
  h text;
  s record;
BEGIN
  IF k IS NULL THEN RETURN; END IF;
  h := private.key_hash(k);
  FOR s IN
    SELECT sh.id FROM public.shops sh
    WHERE public.normalize_wa(sh.whatsapp) IN (
      SELECT wa_key FROM private.wa_proofs WHERE key_hash = h AND verified_at > now() - interval '1 hour'
    )
  LOOP
    INSERT INTO private.shop_keys (shop_id, key_hash) VALUES (s.id, h)
    ON CONFLICT (shop_id) DO UPDATE SET key_hash = excluded.key_hash, created_at = now();
    RETURN NEXT s.id;
  END LOOP;
END;
$$;
revoke all on function public.wa_recover_shops() from public;
grant execute on function public.wa_recover_shops() to anon, authenticated;

-- 8) Nouvelle boutique : essai seulement si le numéro a été vérifié par ce téléphone.
--    Sinon pas d'essai à la création ; il démarre plus tard avec wa_activate_trial.
create or replace function public.protect_shop_monetization()
returns trigger language plpgsql as $$
BEGIN
  IF current_user IN ('anon', 'authenticated') THEN
    IF TG_OP = 'INSERT' THEN
      NEW.plan := 'free';
      NEW.is_verified := false;
      IF EXISTS (SELECT 1 FROM public.shops WHERE id = NEW.id) THEN
        RETURN NEW;
      END IF;
      IF private.key_proves_wa(private.request_key(), public.normalize_wa(NEW.whatsapp)) THEN
        NEW.trial_ends_at := private.trial_for_new_shop(public.normalize_wa(NEW.whatsapp), NEW.id);
      ELSE
        NEW.trial_ends_at := NULL;
      END IF;
    ELSIF TG_OP = 'UPDATE' THEN
      NEW.plan := OLD.plan;
      NEW.is_verified := OLD.is_verified;
      NEW.trial_ends_at := OLD.trial_ends_at;
      PERFORM private.mark_trial_used(public.normalize_wa(NEW.whatsapp), NEW.id, OLD.trial_ends_at);
    END IF;
  END IF;
  RETURN NEW;
END;
$$;
