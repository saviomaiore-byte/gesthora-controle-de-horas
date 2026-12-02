-- Termômetro de produtividade: classe que cada pessoa dá a um programa ou site.
-- Só a própria pessoa lê e grava; gestor e administrador não têm acesso.
create table public.productivity_rules(
 profile_id uuid not null default auth.uid() references public.profiles(id) on delete cascade,
 chave text not null check (length(chave) between 5 and 300 and chave ~ '^(app|site|project):'),
 classe text not null check (classe in ('produtivo','neutro','improdutivo')),
 updated_at timestamptz not null default now(),
 primary key(profile_id,chave)
);
alter table public.productivity_rules enable row level security;
revoke all on public.productivity_rules from public,anon,authenticated;
grant select,insert,update,delete on public.productivity_rules to authenticated;
create policy productivity_rules_own on public.productivity_rules for all to authenticated
 using (profile_id=(select auth.uid()) and (select private.current_role()) is not null)
 with check (profile_id=(select auth.uid()) and (select private.current_role()) is not null);
