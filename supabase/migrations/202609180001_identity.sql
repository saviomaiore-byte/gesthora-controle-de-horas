begin;
create table public.departments (
 id uuid primary key default gen_random_uuid(),
 name text not null unique
);
create table public.profiles (
 id uuid primary key references auth.users(id) on delete restrict,
 full_name text not null check (length(trim(full_name)) > 0),
 department_id uuid references public.departments(id),
 role text not null default 'employee' check (role in ('employee','manager','admin')),
 active boolean not null default false,
 daily_minutes integer not null default 480 check (daily_minutes between 1 and 1440),
 created_at timestamptz not null default now()
);
create schema if not exists private;
revoke all on schema private from public;
grant usage on schema private to authenticated;
create function private.current_role() returns text language sql stable security definer set search_path='' as $$
 select role from public.profiles where id=(select auth.uid()) and active
$$;
create function private.current_department() returns uuid language sql stable security definer set search_path='' as $$
 select department_id from public.profiles where id=(select auth.uid()) and active
$$;
revoke all on function private.current_role(), private.current_department() from public, anon;
grant execute on function private.current_role(), private.current_department() to authenticated;
alter table public.profiles enable row level security;
alter table public.departments enable row level security;
revoke all on public.profiles,public.departments from anon,authenticated;
grant select on public.profiles,public.departments to authenticated;
create policy profile_read on public.profiles for select to authenticated using (
 id=(select auth.uid()) or (select private.current_role())='admin' or
 ((select private.current_role())='manager' and department_id=(select private.current_department()))
);
create policy department_read on public.departments for select to authenticated using ((select private.current_role()) is not null);
-- Role changes and invitations are privileged server actions, never writable by browser clients.
insert into public.departments(name) values ('Fiscal'),('Contábil'),('Jurídico'),('Tecnologia da Informação'),('Marketing'),('Comercial');
commit;
