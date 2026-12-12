-- Récupération d'une boutique sur un nouveau téléphone.
-- Renvoie les identifiants des boutiques liées à la clé envoyée (en-tête x-velora-key).
-- Déjà appliqué sur le projet Supabase « Volora ».
create or replace function public.my_shop_ids()
returns setof text language sql stable security definer set search_path = public, private as $$
  select shop_id from private.shop_keys
  where private.request_key() is not null
    and key_hash = private.key_hash(private.request_key())
$$;
revoke all on function public.my_shop_ids() from public;
grant execute on function public.my_shop_ids() to anon, authenticated;

-- Changer de lien de sauvegarde : remplace la clé de toutes les boutiques de la commerçante.
-- L'ancienne clé (en-tête x-velora-key) ne donne plus aucun accès. Renvoie le nombre de boutiques changées.
create or replace function public.rotate_owner_key(p_new_key text)
returns integer language plpgsql security definer set search_path = public, private as $$
declare
  old_key text := private.request_key();
  n integer;
begin
  if old_key is null then return 0; end if;
  if p_new_key is null or p_new_key !~ '^[0-9a-f]{64}$' then return 0; end if;
  if p_new_key = old_key then return 0; end if;
  update private.shop_keys
     set key_hash = private.key_hash(p_new_key)
   where key_hash = private.key_hash(old_key);
  get diagnostics n = row_count;
  return n;
end $$;
revoke all on function public.rotate_owner_key(text) from public;
grant execute on function public.rotate_owner_key(text) to anon, authenticated;
