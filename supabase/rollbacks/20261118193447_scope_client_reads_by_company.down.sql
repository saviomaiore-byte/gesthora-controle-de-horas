-- Reversão de 20261118193447_scope_client_reads_by_company (arquivo criado como 20261106150000).
-- Definições capturadas da produção (SEU-PROJETO) em 18/11/2026, antes de aplicar.
-- ATENÇÃO: restaura o estado VULNERÁVEL (leitura de clientes entre empresas).
-- Use só se a migração quebrar o app, e reaplique uma correção em seguida.
-- Não fica em supabase/migrations de propósito: não deve rodar automaticamente.

begin;

-- 1. Helper de escopo como estava (perfil sem empresa_id não enxerga colegas).
create or replace function private.can_read_client_in_company(cid uuid)
returns boolean
language sql
stable
security definer
set search_path to ''
as $function$
 select exists(
  select 1 from public.clientes c
  join public.profiles viewer on viewer.id=auth.uid() and viewer.active
  left join public.profiles dono on dono.id=c.created_by
  where c.id=cid
    and (viewer.role='admin' or c.created_by=auth.uid()
         or (viewer.empresa_id is not null and viewer.empresa_id=dono.empresa_id))
 )
$function$;
-- Antes não havia ACL explícita (EXECUTE padrão para PUBLIC).
grant execute on function private.can_read_client_in_company(uuid) to public;

-- 2. Política SELECT da tabela com o helper amplo.
drop policy if exists clients_read on public.clientes;
create policy clients_read on public.clientes
 for select to authenticated
 using (private.can_read_client(id));

-- 3. View de detalhe como estava: SECURITY DEFINER (sem security_invoker), CPF/RG mascarados.
--    É preciso recriá-la, porque create or replace não remove a opção security_invoker.
--    A view de lista depende dela, então as duas são recriadas juntas.
drop view if exists public.vw_clientes_lista_empresa;
drop view if exists public.vw_clientes_detalhe;

create view public.vw_clientes_detalhe
with (security_barrier = true)
as
 select id, nome, cnpj, endereco, telefone, estado_civil, data_nascimento, contrato,
        created_at, updated_at, created_by,
        case when (select private.current_role()) = any (array['admin','manager']) then cpf else null::text end as cpf,
        case when (select private.current_role()) = any (array['admin','manager']) then rg else null::text end as rg
   from public.clientes c
  where (select private.current_role()) is not null and private.can_read_client(id);

create view public.vw_clientes_lista_empresa
with (security_invoker = on)
as
 select id, nome, cnpj, endereco, telefone, estado_civil, data_nascimento, contrato,
        created_at, updated_at, created_by, cpf, rg
   from public.vw_clientes_detalhe
  where private.can_read_client_in_company(id);

revoke all on public.vw_clientes_detalhe from public, anon, authenticated;
grant select on public.vw_clientes_detalhe to authenticated;
revoke all on public.vw_clientes_lista_empresa from public, anon, authenticated;
grant all on public.vw_clientes_lista_empresa to authenticated;

-- 4. Função nova da migração.
drop function if exists private.client_sensitive_fields(uuid);

notify pgrst, 'reload schema';
commit;
