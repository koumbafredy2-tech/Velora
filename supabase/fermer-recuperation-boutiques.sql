-- Appliqué le 2026-12-11 après la récupération d'Eden par le téléphone de Fredy.
-- Plus aucune boutique ne peut être réclamée : la fonction dit seulement si la clé envoyée est la bonne.
create or replace function public.claim_legacy_shop(p_shop_id text)
returns boolean language sql stable security definer set search_path = public, private as $$
  select private.owns_shop(p_shop_id)
$$;
