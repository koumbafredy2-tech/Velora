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
