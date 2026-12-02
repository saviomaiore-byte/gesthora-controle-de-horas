begin;

-- Older active profiles can still have empresa_id NULL even though the app
-- currently has a single active company. Treat that as membership in the
-- sole active company; with multiple active companies, NULL stays unscoped.
create or replace function private.can_read_client_in_company(cid uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
 select exists(
  select 1
  from public.clientes c
  join public.profiles viewer on viewer.id = auth.uid() and viewer.active
  left join public.profiles owner_profile on owner_profile.id = c.created_by
  left join lateral (
   select e.id
   from public.empresas e
   where e.ativo
     and (select count(*) from public.empresas e2 where e2.ativo) = 1
  ) sole_company on true
  where c.id = cid
    and (
     viewer.role = 'admin'
     or c.created_by = auth.uid()
     or (
      coalesce(viewer.empresa_id, sole_company.id) is not null
      and coalesce(viewer.empresa_id, sole_company.id)
          = coalesce(owner_profile.empresa_id, sole_company.id)
     )
    )
 )
$$;

-- Keep the broad helper used by internal routines. The PostgREST table path
-- must enforce the narrower, company-scoped rule independently.
drop policy if exists clients_read on public.clientes;
create policy clients_read on public.clientes
 for select to authenticated
 using (private.can_read_client_in_company(id));

-- The detail view is directly exposed through PostgREST. Run it with the
-- caller's grants and RLS, and apply the same company/titular scope there.
-- CPF/RG remain inaccessible on the base table; a narrow helper returns them
-- only to managers/admins who are allowed to read that client.
create or replace function private.client_sensitive_fields(p_cliente_id uuid)
returns table(cpf text, rg text)
language sql
stable
security definer
set search_path = ''
as $$
 select c.cpf, c.rg
 from public.clientes c
 where c.id = p_cliente_id
   and (select private.current_role()) in ('admin', 'manager')
   and private.can_read_client_in_company(p_cliente_id)
$$;

revoke all on function private.client_sensitive_fields(uuid) from public, anon, authenticated;
grant execute on function private.client_sensitive_fields(uuid) to authenticated;

revoke all on function private.can_read_client_in_company(uuid) from public, anon, authenticated;
grant execute on function private.can_read_client_in_company(uuid) to authenticated;

create or replace view public.vw_clientes_detalhe
with (security_invoker = true, security_barrier = true)
as
select
 c.id, c.nome, c.cnpj, c.endereco, c.telefone, c.estado_civil,
 c.data_nascimento, c.contrato, c.created_at, c.updated_at, c.created_by,
 dados.cpf, dados.rg
from public.clientes c
left join lateral private.client_sensitive_fields(c.id) dados on true
where (select private.current_role()) is not null
  and private.can_read_client_in_company(c.id);

revoke all on public.vw_clientes_detalhe from public, anon, authenticated;
grant select on public.vw_clientes_detalhe to authenticated;

-- Keep the UI list view's invoker semantics and ensure its grant stays limited.
revoke all on public.vw_clientes_lista_empresa from public, anon, authenticated;
grant select on public.vw_clientes_lista_empresa to authenticated;

notify pgrst, 'reload schema';
commit;
