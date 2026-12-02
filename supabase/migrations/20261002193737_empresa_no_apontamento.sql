begin;

-- Empresa é escolhida por lançamento e independe do cliente: um mesmo cliente
-- pode ser atendido por mais de uma empresa do grupo. Cada usuário mantém a
-- própria lista; quem revisa os apontamentos de alguém enxerga as dessa pessoa.
create table public.empresas (
 id uuid primary key default gen_random_uuid(),
 nome text not null constraint empresa_nome_valido check(length(btrim(nome))>0),
 ativo boolean not null default true,
 created_at timestamptz not null default now(),
 created_by uuid not null default auth.uid() references public.profiles(id)
);
-- Nome único por dono, não global: dois usuários podem cadastrar a mesma empresa
-- sem que um descubra a existência do cadastro do outro.
create unique index empresa_nome_por_dono on public.empresas(created_by,lower(btrim(nome)));

create function private.can_read_empresa(eid uuid) returns boolean
language sql stable security definer set search_path='' as $$
 select (select private.current_role()) is not null and exists(
  select 1 from public.empresas e where e.id=eid and (
   e.created_by=(select auth.uid()) or private.can_review_user(e.created_by)))
$$;
revoke all on function private.can_read_empresa(uuid) from public,anon;
grant execute on function private.can_read_empresa(uuid) to authenticated;

alter table public.empresas enable row level security;
revoke all on public.empresas from public,anon,authenticated;
grant select,insert,update,delete on public.empresas to authenticated;

create policy empresas_read on public.empresas for select to authenticated
 using(private.can_read_empresa(id));
create policy empresas_insert on public.empresas for insert to authenticated
 with check((select private.current_role()) is not null and created_by=(select auth.uid()));
create policy empresas_update on public.empresas for update to authenticated
 using((select private.current_role()) is not null and (created_by=(select auth.uid()) or (select private.current_role())='admin'))
 with check((select private.current_role()) is not null and (created_by=(select auth.uid()) or (select private.current_role())='admin'));
create policy empresas_delete on public.empresas for delete to authenticated
 using((select private.current_role()) is not null and (created_by=(select auth.uid()) or (select private.current_role())='admin'));

-- Nullable: não há valor correto para os registros já existentes, e exigir
-- preenchimento quebraria a coleta automática, que não conhece empresa.
alter table public.apontamentos add column empresa_id uuid references public.empresas(id);
create index on public.apontamentos(empresa_id);
create index on public.empresas(created_by);

-- A chave estrangeira não passa por RLS, então sem esta checagem seria possível
-- apontar para a empresa de outro usuário informando o id diretamente.
create function public.checar_empresa_apontamento() returns trigger
language plpgsql security invoker set search_path='' as $$
begin
 if new.empresa_id is not null and not private.can_read_empresa(new.empresa_id)
 then raise exception 'Empresa sem acesso'; end if;
 return new;
end $$;
revoke all on function public.checar_empresa_apontamento() from public,anon,authenticated;
create trigger trg_checar_empresa before insert or update on public.apontamentos
 for each row execute function public.checar_empresa_apontamento();

commit;
