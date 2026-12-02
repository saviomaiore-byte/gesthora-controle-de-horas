-- Migration 2/4: depends on private_projects_01_schema_rls.
-- Bucket restrictions are enforced by the Storage API; RLS protects metadata
-- and authorizes uploads, downloads, signed URL creation and replacement.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('project-covers', 'project-covers', false, 5242880,
        array['image/jpeg', 'image/png', 'image/webp']::text[])
on conflict (id) do update
set public = false,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

-- Keep unrelated buckets/policies intact. At baseline there are no Storage
-- policies; only these authenticated owner policies grant access to this bucket.

drop policy if exists project_covers_select on storage.objects;
create policy project_covers_select on storage.objects
for select to authenticated
using (
  bucket_id = 'project-covers'
  and name ~ '^[^/]+/[^/]+/[^/]+$'
  and (storage.foldername(name))[1] = (select auth.uid())::text
  and exists (
    select 1 from public.projetos p
    where p.id::text = (storage.foldername(name))[2]
      and p.created_by = (select auth.uid())
  )
);

drop policy if exists project_covers_insert on storage.objects;
create policy project_covers_insert on storage.objects
for insert to authenticated
with check (
  bucket_id = 'project-covers'
  and name ~ '^[^/]+/[^/]+/[^/]+$'
  and (storage.foldername(name))[1] = (select auth.uid())::text
  and exists (
    select 1 from public.projetos p
    where p.id::text = (storage.foldername(name))[2]
      and p.created_by = (select auth.uid())
  )
);

drop policy if exists project_covers_update on storage.objects;
create policy project_covers_update on storage.objects
for update to authenticated
using (
  bucket_id = 'project-covers'
  and name ~ '^[^/]+/[^/]+/[^/]+$'
  and (storage.foldername(name))[1] = (select auth.uid())::text
  and exists (
    select 1 from public.projetos p
    where p.id::text = (storage.foldername(name))[2]
      and p.created_by = (select auth.uid())
  )
)
with check (
  bucket_id = 'project-covers'
  and name ~ '^[^/]+/[^/]+/[^/]+$'
  and (storage.foldername(name))[1] = (select auth.uid())::text
  and exists (
    select 1 from public.projetos p
    where p.id::text = (storage.foldername(name))[2]
      and p.created_by = (select auth.uid())
  )
);

drop policy if exists project_covers_delete on storage.objects;
create policy project_covers_delete on storage.objects
for delete to authenticated
using (
  bucket_id = 'project-covers'
  and name ~ '^[^/]+/[^/]+/[^/]+$'
  and (storage.foldername(name))[1] = (select auth.uid())::text
  and exists (
    select 1 from public.projetos p
    where p.id::text = (storage.foldername(name))[2]
      and p.created_by = (select auth.uid())
  )
);

-- A key is private object identity, not a URL or credential. No object-existence
-- FK: upload first, then set the key; replacing/deleting files uses Storage API.
-- Projetos RLS already requires an active creator; EXISTS above inherits it.
alter table public.projetos
add constraint projeto_cover_key_valida check (
  cover_key is null or (
    created_by is not null
    and cover_key ~ '^[^/]+/[^/]+/[^/]+$'
    and split_part(cover_key, '/', 1) = created_by::text
    and split_part(cover_key, '/', 2) = id::text
  )
);

comment on column public.projetos.cover_key is
'Private project-covers object key: {user_id}/{project_id}/{filename}. Never store URLs. Generate signed URLs with the authenticated client, recommended expiry 300 seconds.';

comment on policy project_covers_select on storage.objects is
'Private project covers: active creator only, through projetos RLS. Signed URLs grant temporary bearer access; never persist signed URLs.';

