begin;

-- Perfis e clientes passam a ter leitura aberta a qualquer usuário ativo:
-- obrigações (eventos) mostram cliente e responsável para todo mundo, não só
-- para quem já tinha relação de dono/gestor com aquele registro.
drop policy profile_read on public.profiles;
create policy profile_read on public.profiles for select to authenticated
 using ((select private.current_role()) is not null);

create or replace function private.can_read_client(cid uuid) returns boolean
language sql stable security definer set search_path='' as $$
 select (select private.current_role()) is not null
  and exists(select 1 from public.clientes c where c.id=cid)
$$;

create table public.tipos_obrigacao(
 id uuid primary key default gen_random_uuid(),
 nome text not null constraint tipo_obrigacao_nome_valido check(length(trim(nome))>0),
 ativo boolean not null default true,
 created_at timestamptz not null default now(),
 created_by uuid not null default auth.uid() references public.profiles(id)
);
create unique index tipos_obrigacao_nome_uidx on public.tipos_obrigacao(lower(btrim(nome)));
alter table public.tipos_obrigacao enable row level security;
revoke all on public.tipos_obrigacao from public,anon,authenticated;
grant select,insert,update,delete on public.tipos_obrigacao to authenticated;
create policy tipos_obrigacao_read on public.tipos_obrigacao for select to authenticated
 using ((select private.current_role()) is not null);
create policy tipos_obrigacao_insert on public.tipos_obrigacao for insert to authenticated
 with check ((select private.current_role()) in ('admin','manager'));
create policy tipos_obrigacao_update on public.tipos_obrigacao for update to authenticated
 using ((select private.current_role()) in ('admin','manager'))
 with check ((select private.current_role()) in ('admin','manager'));
create policy tipos_obrigacao_delete on public.tipos_obrigacao for delete to authenticated
 using ((select private.current_role()) in ('admin','manager'));

create table public.cliente_tipos_obrigacao(
 cliente_id uuid not null references public.clientes(id) on delete cascade,
 tipo_obrigacao_id uuid not null references public.tipos_obrigacao(id) on delete restrict,
 created_at timestamptz not null default now(),
 primary key (cliente_id,tipo_obrigacao_id)
);
alter table public.cliente_tipos_obrigacao enable row level security;
revoke all on public.cliente_tipos_obrigacao from public,anon,authenticated;
grant select,insert,delete on public.cliente_tipos_obrigacao to authenticated;
create policy cliente_tipos_obrigacao_read on public.cliente_tipos_obrigacao for select to authenticated
 using ((select private.current_role()) is not null);
create policy cliente_tipos_obrigacao_insert on public.cliente_tipos_obrigacao for insert to authenticated
 with check ((select private.current_role()) in ('admin','manager'));
create policy cliente_tipos_obrigacao_delete on public.cliente_tipos_obrigacao for delete to authenticated
 using ((select private.current_role()) in ('admin','manager'));

commit;
