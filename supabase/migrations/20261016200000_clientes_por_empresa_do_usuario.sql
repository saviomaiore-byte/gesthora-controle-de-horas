begin;

-- can_read_client (20261007150000) abriu a leitura de clientes pra "qualquer
-- usuário ativo" — hoje qualquer pessoa vê a lista inteira, independente de
-- quem cadastrou. O pedido é restringir por empresa: só quem está na mesma
-- empresa de quem cadastrou o cliente (ou um admin) pode vê-lo. Não existia
-- nenhum vínculo usuário→empresa; esta migração cria esse campo.
alter table public.profiles add column empresa_id uuid references public.empresas(id);
create index idx_profiles_empresa on public.profiles(empresa_id);

-- Hoje só existe uma empresa cadastrada (Empresa Exemplo): todo usuário
-- ativo sem empresa definida começa vinculado a ela, pra ninguém perder
-- acesso aos clientes que já via. Isso é um backfill de transição, não uma
-- regra permanente — assume que há exatamente uma empresa no banco agora.
do $mig$
declare unica_empresa uuid; total int;
begin
 select count(*) into total from public.empresas;
 if total=1 then
  select id into unica_empresa from public.empresas limit 1;
  update public.profiles set empresa_id=unica_empresa where active and empresa_id is null;
 else
  raise notice 'Backfill de empresa_id pulado: % empresas cadastradas (esperado 1). Defina manualmente pela tela de usuários.', total;
 end if;
end
$mig$;

create or replace function private.can_read_client(cid uuid) returns boolean
language sql stable security definer set search_path='' as $$
 select exists(
  select 1 from public.clientes c
  join public.profiles viewer on viewer.id=auth.uid() and viewer.active
  left join public.profiles dono on dono.id=c.created_by
  where c.id=cid
    -- Quem cadastrou sempre vê o próprio cliente, mesmo sem empresa definida
    -- ainda (dono left join: cliente sem created_by/perfil não quebra aqui).
    and (viewer.role='admin' or c.created_by=auth.uid()
         or (viewer.empresa_id is not null and viewer.empresa_id=dono.empresa_id))
 )
$$;

-- admin_list_profiles/admin_update_profile ganham o campo empresa, igual já
-- tinham pra departamento. create or replace não pode mudar o shape de um
-- returns table(...); precisa dropar antes de recriar com as duas colunas novas.
drop function if exists public.admin_list_profiles();
create or replace function public.admin_list_profiles()
returns table(id uuid,full_name text,email text,role text,department_id uuid,department_name text,
 empresa_id uuid,empresa_name text,active boolean,created_at timestamptz)
language plpgsql security definer set search_path='' as $$
begin
 if private.current_role() is distinct from 'admin' then raise exception 'Apenas administradores podem listar usuários'; end if;
 return query
  select p.id,p.full_name,u.email::text,p.role,p.department_id,d.name,p.empresa_id,e.nome,p.active,p.created_at
  from public.profiles p
  join auth.users u on u.id=p.id
  left join public.departments d on d.id=p.department_id
  left join public.empresas e on e.id=p.empresa_id
  order by p.full_name;
end $$;
revoke all on function public.admin_list_profiles() from public,anon;
grant execute on function public.admin_list_profiles() to authenticated;

-- create or replace com um parâmetro novo no fim (mesmo com default) registra
-- uma sobrecarga nova em vez de substituir a de 5 argumentos — sem o drop
-- explícito as duas conviveriam e toda chamada de 5 argumentos ficaria ambígua.
drop function if exists public.admin_update_profile(uuid,text,text,uuid,boolean);
create or replace function public.admin_update_profile(
 p_user_id uuid,p_full_name text,p_role text,p_department_id uuid,p_active boolean,p_empresa_id uuid default null
) returns public.profiles
language plpgsql security definer set search_path='' as $$
declare clean_name text:=nullif(btrim(p_full_name),''); resultado public.profiles;
begin
 if private.current_role() is distinct from 'admin' then raise exception 'Apenas administradores podem editar usuários'; end if;
 if p_user_id=auth.uid() then raise exception 'Use outra conta admin para alterar este perfil'; end if;
 if clean_name is null then raise exception 'Nome inválido'; end if;
 if p_role is null or p_role not in ('employee','manager','admin') then raise exception 'Papel inválido'; end if;
 if p_department_id is not null and not exists(select 1 from public.departments where id=p_department_id) then
  raise exception 'Departamento inválido';
 end if;
 if p_empresa_id is not null and not exists(select 1 from public.empresas where id=p_empresa_id) then
  raise exception 'Empresa inválida';
 end if;
 update public.profiles set full_name=clean_name,role=p_role,department_id=p_department_id,
  active=p_active,empresa_id=p_empresa_id
  where id=p_user_id returning * into resultado;
 if not found then raise exception 'Usuário não encontrado'; end if;
 return resultado;
end $$;
revoke all on function public.admin_update_profile(uuid,text,text,uuid,boolean,uuid) from public,anon;
grant execute on function public.admin_update_profile(uuid,text,text,uuid,boolean,uuid) to authenticated;

notify pgrst,'reload schema';
commit;
