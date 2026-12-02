begin;

-- A tentativa anterior (20261016200000) apertou private.can_read_client, mas
-- essa função também é a RLS por trás de várias outras rotinas que dependem
-- de leitura ampla de clientes por design: aprovação de apontamento
-- (checar_acesso_apontamento), carteiras (qualquer funcionário administra
-- qualquer carteira) e o núcleo de obrigações inteiro (compliance precisa
-- enxergar cliente de qualquer departamento). Restringir ali quebrou essas
-- seis áreas. Volta can_read_client pro comportamento original amplo —
-- "qualquer usuário ativo lê qualquer cliente" continua valendo pra RLS e
-- pra tudo que depende dela.
create or replace function private.can_read_client(cid uuid) returns boolean
language sql stable security definer set search_path='' as $$
 select (select private.current_role()) is not null
  and exists(select 1 from public.clientes c where c.id=cid)
$$;

-- A restrição por empresa pedida é só pra tela de Cadastros → Clientes (o
-- "lista de clientes" que mostra pra todo mundo hoje). Em vez de mexer na
-- RLS, entra como um filtro adicional, mais estreito, por cima dela: dono
-- sempre vê o próprio cliente, admin vê todos, e o resto só vê cliente de
-- colega da mesma empresa.
create or replace function private.can_read_client_in_company(cid uuid) returns boolean
language sql stable security definer set search_path='' as $$
 select exists(
  select 1 from public.clientes c
  join public.profiles viewer on viewer.id=auth.uid() and viewer.active
  left join public.profiles dono on dono.id=c.created_by
  where c.id=cid
    and (viewer.role='admin' or c.created_by=auth.uid()
         or (viewer.empresa_id is not null and viewer.empresa_id=dono.empresa_id))
 )
$$;

-- vw_clientes_detalhe já aplica can_read_client (amplo) e o mascaramento de
-- cpf/rg; esta view só empilha o filtro de empresa por cima, sem duplicar
-- nenhuma das duas lógicas. É essa que a tela de Cadastros passa a usar.
create or replace view public.vw_clientes_lista_empresa
with (security_invoker=on) as
 select * from public.vw_clientes_detalhe where private.can_read_client_in_company(id);

revoke all on public.vw_clientes_lista_empresa from public,anon;
grant select on public.vw_clientes_lista_empresa to authenticated;

notify pgrst,'reload schema';
commit;
