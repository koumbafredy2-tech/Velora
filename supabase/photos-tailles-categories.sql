-- Velora : photos en plus, tailles des articles et rayons de chaque boutique.
-- À coller une seule fois dans Supabase > SQL Editor > Run.
-- Sans danger : n'ajoute que trois colonnes vides, ne touche à aucun article existant.
-- Les règles de sécurité (RLS) déjà en place sur public.articles s'appliquent aussi à ces colonnes.

alter table public.articles
  add column if not exists photos text[] not null default '{}',
  add column if not exists tailles text not null default '';

alter table public.articles
  drop constraint if exists articles_photos_max_2,
  add constraint articles_photos_max_2 check (coalesce(array_length(photos, 1), 0) <= 2),
  drop constraint if exists articles_tailles_longueur,
  add constraint articles_tailles_longueur check (char_length(tailles) <= 60);

-- « Ce que je vends » : rayons choisis par chaque commerçante (ex. {fashion,bags,perfume}).
alter table public.shops
  add column if not exists categories text[] not null default '{}';
