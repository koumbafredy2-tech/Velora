-- Essai gratuit de 15 jours : une seule fois par numéro WhatsApp.
-- À appliquer sur le projet Supabase « Volora ».

-- 1) Numéro normalisé : chiffres seulement, sans 00, sans indicatif 241, sans 0 de tête.
--    « +241 077 69 00 88 », « 077690088 » et « 00241 77690088 » donnent tous « 77690088 ».
create or replace function public.normalize_wa(raw text)
returns text language sql immutable as $$
  select nullif(
    regexp_replace(
      regexp_replace(
        regexp_replace(regexp_replace(coalesce(raw, ''), '\D', '', 'g'), '^00', ''),
      '^241', ''),
    '^0+', ''),
  '')
$$;

-- 2) Registre des numéros qui ont déjà eu l'essai. Il reste même si la boutique est supprimée.
--    RLS activé sans règle : le navigateur ne peut ni le lire ni le modifier.
create table if not exists public.trial_history (
  wa_key text primary key,
  first_shop_id text,
  trial_ends_at timestamptz not null,
  created_at timestamptz not null default now()
);
alter table public.trial_history enable row level security;

-- 3) Fonctions internes, rangées dans un schéma « private » que le site ne peut pas appeler directement.
create schema if not exists private;
revoke all on schema private from public;
grant usage on schema private to anon, authenticated;

-- Renvoie la date de fin d'essai pour une nouvelle boutique et inscrit le numéro au registre.
create or replace function private.trial_for_new_shop(k text, shop_id text)
returns timestamptz language plpgsql security definer set search_path = public as $$
DECLARE
  prev_end timestamptz;
  new_end timestamptz;
BEGIN
  IF k IS NULL THEN
    RETURN NULL;                      -- pas de numéro valable, pas d'essai
  END IF;
  SELECT trial_ends_at INTO prev_end FROM public.trial_history WHERE wa_key = k;
  IF prev_end IS NOT NULL THEN
    RETURN prev_end;                  -- numéro déjà connu : même date, sans rallonge
  END IF;
  new_end := now() + interval '15 days';
  INSERT INTO public.trial_history (wa_key, first_shop_id, trial_ends_at)
  VALUES (k, shop_id, new_end) ON CONFLICT (wa_key) DO NOTHING;
  RETURN new_end;
END;
$$;

-- Marque un numéro comme « essai utilisé » (quand une boutique change de numéro).
create or replace function private.mark_trial_used(k text, shop_id text, ends timestamptz)
returns void language plpgsql security definer set search_path = public as $$
BEGIN
  IF k IS NOT NULL AND ends IS NOT NULL THEN
    INSERT INTO public.trial_history (wa_key, first_shop_id, trial_ends_at)
    VALUES (k, shop_id, ends) ON CONFLICT (wa_key) DO NOTHING;
  END IF;
END;
$$;

revoke all on function private.trial_for_new_shop(text, text) from public;
revoke all on function private.mark_trial_used(text, text, timestamptz) from public;
grant execute on function private.trial_for_new_shop(text, text) to anon, authenticated;
grant execute on function private.mark_trial_used(text, text, timestamptz) to anon, authenticated;

-- 4) Trigger des boutiques (sans security definer, pour que le test anon/authenticated reste valable).
create or replace function public.protect_shop_monetization()
returns trigger language plpgsql as $$
BEGIN
  IF current_user IN ('anon', 'authenticated') THEN
    IF TG_OP = 'INSERT' THEN
      NEW.plan := 'free';
      NEW.is_verified := false;
      -- Le site renvoie la boutique en « upsert » à chaque modification :
      -- si elle existe déjà, ce n'est pas une nouvelle boutique.
      IF EXISTS (SELECT 1 FROM public.shops WHERE id = NEW.id) THEN
        RETURN NEW;
      END IF;
      NEW.trial_ends_at := private.trial_for_new_shop(public.normalize_wa(NEW.whatsapp), NEW.id);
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

-- 5) La limite de 5 articles côté base ignorait l'essai : on la lève pendant l'essai et pour Pro/VIP.
create or replace function public.check_free_article_limit()
returns trigger language plpgsql security definer set search_path = public as $$
DECLARE
  has_paid_plan boolean;
  active_count integer;
BEGIN
  IF COALESCE(NEW.vendu, false) = true THEN
    RETURN NEW;
  END IF;

  SELECT EXISTS (
    SELECT 1 FROM public.subscriptions
    WHERE shop_id = NEW.boutique_id AND plan IN ('pro', 'vip') AND status = 'active'
      AND (expires_at IS NULL OR expires_at > now())
  ) OR EXISTS (
    SELECT 1 FROM public.shops
    WHERE id = NEW.boutique_id
      AND (plan IN ('pro', 'vip') OR is_verified OR trial_ends_at > now())
  ) INTO has_paid_plan;

  IF has_paid_plan THEN
    RETURN NEW;
  END IF;

  SELECT COUNT(*) INTO active_count FROM public.articles
  WHERE boutique_id = NEW.boutique_id AND COALESCE(vendu, false) = false AND id <> NEW.id;

  IF active_count >= 5 THEN
    RAISE EXCEPTION 'LIMIT_REACHED: Offre Découverte limitée à 5 articles actifs. Passez en Pro pour publier en illimité.'
      USING ERRCODE = 'P0001';
  END IF;
  RETURN NEW;
END;
$$;

-- 6) Boutique existante (Eden) : essai porté à 15 jours et numéro inscrit au registre.
update public.shops set trial_ends_at = created_at + interval '15 days'
where trial_ends_at is not null;
insert into public.trial_history (wa_key, first_shop_id, trial_ends_at)
select public.normalize_wa(whatsapp), id, trial_ends_at from public.shops
where trial_ends_at is not null and public.normalize_wa(whatsapp) is not null
on conflict (wa_key) do nothing;
