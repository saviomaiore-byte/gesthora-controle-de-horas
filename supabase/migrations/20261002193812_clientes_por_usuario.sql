begin;

-- Clientes passam a ser pessoais: qualquer conta ativa cria quantos quiser e
-- enxerga apenas os seus. Antes, só admin/gestor podiam criar, e ambos viam
-- todos os clientes da base.
create or replace function private.can_read_client(cid uuid) returns boolean
language sql stable security definer set search_path='' as $$
 select (select private.current_role()) is not null and exists(
  select 1 from public.clientes c where c.id=cid and (
   c.created_by=(select auth.uid())
   or private.can_review_user(c.created_by)
   -- Sem este ramo, lançar tempo num projeto compartilhado de outra pessoa
   -- falharia: o trigger infere cliente_id do projeto e exigiria acesso a ele.
   or exists(select 1 from public.projetos p
             where p.cliente_id=cid and private.can_read_project(p.id))))
$$;

drop policy clients_read on public.clientes;
drop policy clients_insert on public.clientes;
drop policy clients_update on public.clientes;
drop policy clients_delete on public.clientes;

create policy clients_read on public.clientes for select to authenticated
 using(private.can_read_client(id));
create policy clients_insert on public.clientes for insert to authenticated
 with check((select private.current_role()) is not null and created_by=(select auth.uid()));
create policy clients_update on public.clientes for update to authenticated
 using((select private.current_role()) is not null and (created_by=(select auth.uid()) or (select private.current_role())='admin'))
 with check((select private.current_role()) is not null and (created_by=(select auth.uid()) or (select private.current_role())='admin'));
-- Era exclusivo do admin; agora o dono também apaga o que cadastrou.
create policy clients_delete on public.clientes for delete to authenticated
 using((select private.current_role()) is not null and (created_by=(select auth.uid()) or (select private.current_role())='admin'));

commit;
