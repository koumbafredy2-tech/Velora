-- Sécuriser les boutiques : seule la commerçante qui a créé une boutique peut la modifier,
-- la supprimer, ou toucher à ses articles. Tout le monde peut toujours les voir.
-- À appliquer sur le projet Supabase « Volora ». Ne touche pas à l'essai unique par numéro.
--
-- Principe : à la création d'une boutique, le téléphone de la commerçante tire une clé secrète
-- au hasard (gardée dans le navigateur) et l'envoie dans l'en-tête « x-velora-key ».
-- La base n'en garde que l'empreinte (sha256). Ensuite, chaque écriture doit présenter la même clé.

-- 1) Registre des clés, dans le schéma private (illisible depuis le site).
create schema if not exists private;
create table if not exists private.shop_keys (
  shop_id text primary key references public.shops(id) on delete cascade,
  key_hash text not null,
  created_at timestamptz not null default now()
);
revoke all on private.shop_keys from public, anon, authenticated;

-- Clé envoyée par le navigateur (null si absente ou trop courte).
create or replace function private.request_key()
returns text language sql stable as $$
  select case when length(k) >= 32 then k end
  from (select nullif(current_setting('request.headers', true), '')::json ->> 'x-velora-key' as k) h
$$;

create or replace function private.key_hash(k text)
returns text language sql immutable as $$
  select encode(sha256(convert_to(k, 'UTF8')), 'hex')
$$;

-- Vrai si la clé envoyée est celle de la boutique.
create or replace function private.owns_shop(sid text)
returns boolean language sql stable security definer set search_path = public, private as $$
  select exists (
    select 1 from private.shop_keys
    where shop_id = sid and key_hash = private.key_hash(private.request_key())
  )
$$;

-- Vrai si cette boutique n'a encore aucune clé (boutique toute neuve).
create or replace function private.shop_has_no_key(sid text)
returns boolean language sql stable security definer set search_path = public, private as $$
  select not exists (select 1 from private.shop_keys where shop_id = sid)
$$;

revoke all on function private.request_key(), private.key_hash(text),
  private.owns_shop(text), private.shop_has_no_key(text) from public;
grant execute on function private.request_key(), private.key_hash(text),
  private.owns_shop(text), private.shop_has_no_key(text) to anon, authenticated;

-- 2) À la création d'une boutique, on enregistre l'empreinte de sa clé.
create or replace function private.register_shop_key()
returns trigger language plpgsql security definer set search_path = public, private as $$
BEGIN
  -- (Pas de test sur current_user ici : dans une fonction security definer il vaut toujours le propriétaire.
  --  La règle shops_creation exige déjà la clé pour le site.)
  IF private.request_key() IS NOT NULL THEN
    INSERT INTO private.shop_keys (shop_id, key_hash)
    VALUES (NEW.id, private.key_hash(private.request_key()))
    ON CONFLICT (shop_id) DO NOTHING;
  END IF;
  RETURN NEW;
END;
$$;
drop trigger if exists trg_register_shop_key on public.shops;
create trigger trg_register_shop_key after insert on public.shops
  for each row execute function private.register_shop_key();

-- 3) Le site ne peut pas réactiver une boutique suspendue par Velora (colonne actif).
create or replace function private.protect_shop_moderation()
returns trigger language plpgsql as $$
BEGIN
  IF current_user IN ('anon', 'authenticated') THEN
    IF TG_OP = 'INSERT' THEN
      NEW.actif := true;
    ELSE
      NEW.actif := OLD.actif;
    END IF;
  END IF;
  RETURN NEW;
END;
$$;
drop trigger if exists trg_protect_shop_moderation on public.shops;
create trigger trg_protect_shop_moderation before insert or update on public.shops
  for each row execute function private.protect_shop_moderation();

-- 4) Récupération des boutiques créées avant cette mise à jour (Eden) :
--    le premier téléphone qui la réclame avec sa clé en devient propriétaire, une seule fois.
--    Ne marche que pour les boutiques créées avant le 2026-12-11 à 04:00 UTC et réclamées avant le 2027-01-15.
create or replace function public.claim_legacy_shop(p_shop_id text)
returns boolean language plpgsql security definer set search_path = public, private as $$
DECLARE
  k text := private.request_key();
BEGIN
  IF k IS NULL THEN RETURN false; END IF;
  IF private.owns_shop(p_shop_id) THEN RETURN true; END IF;
  IF now() > '2027-01-15'::timestamptz THEN RETURN false; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.shops WHERE id = p_shop_id AND created_at < '2026-12-11 04:00+00'::timestamptz) THEN
    RETURN false;
  END IF;
  INSERT INTO private.shop_keys (shop_id, key_hash) VALUES (p_shop_id, private.key_hash(k))
  ON CONFLICT (shop_id) DO NOTHING;
  RETURN private.owns_shop(p_shop_id);
END;
$$;
revoke all on function public.claim_legacy_shop(text) from public;
grant execute on function public.claim_legacy_shop(text) to anon, authenticated;

-- 5) Nouvelles règles d'accès.
drop policy if exists "Accès public shops" on public.shops;
drop policy if exists "Accès public articles" on public.articles;
drop policy if exists "articles_all_access" on public.articles;

create policy "shops_lecture" on public.shops for select to anon, authenticated using (true);
create policy "shops_creation" on public.shops for insert to anon, authenticated
  with check (private.request_key() is not null);
  -- (Le site renvoie la boutique en « upsert » : si elle existe déjà, c'est la règle de modification
  --  ci-dessous qui décide, donc une clé étrangère est refusée.)
create policy "shops_modif_proprietaire" on public.shops for update to anon, authenticated
  using (private.owns_shop(id)) with check (private.owns_shop(id));
create policy "shops_suppr_proprietaire" on public.shops for delete to anon, authenticated
  using (private.owns_shop(id));

create policy "articles_lecture" on public.articles for select to anon, authenticated using (true);
create policy "articles_creation" on public.articles for insert to anon, authenticated
  with check (private.owns_shop(boutique_id));
create policy "articles_modif_proprietaire" on public.articles for update to anon, authenticated
  using (private.owns_shop(boutique_id)) with check (private.owns_shop(boutique_id));
create policy "articles_suppr_proprietaire" on public.articles for delete to anon, authenticated
  using (private.owns_shop(boutique_id));

-- 6) Ménage : le site n'a jamais besoin de vider une table ni de toucher aux anciennes tables.
revoke truncate, references, trigger on all tables in schema public from anon, authenticated;
revoke insert, update, delete on public.boutiques, public.demandes_certification, public.signalements
  from anon, authenticated;
