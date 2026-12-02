-- Harden existing Hour Counter schema; preserve users and business records.
alter view public.vw_horas_por_funcionario set (security_invoker=true);
alter view public.vw_horas_por_cliente set (security_invoker=true);
alter view public.vw_horas_por_projeto set (security_invoker=true);
revoke all on public.vw_horas_por_funcionario,public.vw_horas_por_cliente,public.vw_horas_por_projeto from public,anon,authenticated;
grant select on public.vw_horas_por_funcionario,public.vw_horas_por_cliente,public.vw_horas_por_projeto to authenticated;

alter table public.projetos add column department_id uuid references public.departments(id);
create table public.project_members (
 projeto_id uuid not null references public.projetos(id) on delete cascade,
 profile_id uuid not null references public.profiles(id) on delete cascade,
 primary key(projeto_id,profile_id)
);
alter table public.project_members enable row level security;

-- Narrow, internal authorization lookups. No client-supplied role is trusted.
create function private.can_manage_project(pid uuid) returns boolean
language sql stable security definer set search_path='' as $$
 select auth.uid() is not null and exists (
 select 1 from public.profiles me join public.projetos p on p.id=pid
 where me.id=auth.uid() and me.active and (
 me.role='admin' or (me.role='manager' and p.department_id=me.department_id)))
$$;
create function private.can_read_project(pid uuid) returns boolean
language sql stable security definer set search_path='' as $$
 select auth.uid() is not null and exists (
 select 1 from public.profiles me join public.projetos p on p.id=pid
 where me.id=auth.uid() and me.active and (
 me.role='admin' or (me.role='manager' and p.department_id=me.department_id)
 or p.created_by=me.id or p.visivel_para_todos
 or exists(select 1 from public.project_members m where m.projeto_id=p.id and m.profile_id=me.id)))
$$;
create function private.can_read_client(cid uuid) returns boolean
language sql stable security definer set search_path='' as $$
 select auth.uid() is not null and exists(
 select 1 from public.profiles me where me.id=auth.uid() and me.active and (
 me.role in ('admin','manager') or exists(
 select 1 from public.projetos p where p.cliente_id=cid and private.can_read_project(p.id))))
$$;
create function private.can_review_user(uid uuid) returns boolean
language sql stable security definer set search_path='' as $$
 select auth.uid() is not null and exists(
 select 1 from public.profiles me join public.profiles target on target.id=uid
 where me.id=auth.uid() and me.active and
 (me.role='admin' or (me.role='manager' and me.department_id=target.department_id and me.id<>target.id)))
$$;
revoke all on function private.can_manage_project(uuid),private.can_read_project(uuid),private.can_read_client(uuid),private.can_review_user(uuid) from public,anon;
grant execute on function private.can_manage_project(uuid),private.can_read_project(uuid),private.can_read_client(uuid),private.can_review_user(uuid) to authenticated;

do $$ declare p record; begin
 for p in select policyname,tablename from pg_policies where schemaname='public' and tablename in ('clientes','projetos','apontamentos')
 loop execute format('drop policy %I on public.%I',p.policyname,p.tablename); end loop;
end $$;
revoke all on public.clientes,public.projetos,public.apontamentos,public.project_members from public,anon,authenticated;
grant select,insert,update,delete on public.clientes,public.projetos,public.apontamentos,public.project_members to authenticated;

create policy clients_read on public.clientes for select to authenticated using(private.can_read_client(id));
create policy clients_insert on public.clientes for insert to authenticated with check(
 (select private.current_role()) in ('admin','manager') and created_by=(select auth.uid()));
create policy clients_update on public.clientes for update to authenticated
 using((select private.current_role())='admin' or ((select private.current_role())='manager' and created_by=(select auth.uid())))
 with check((select private.current_role())='admin' or ((select private.current_role())='manager' and created_by=(select auth.uid())));
create policy clients_delete on public.clientes for delete to authenticated using((select private.current_role())='admin');

create policy projects_read on public.projetos for select to authenticated using(private.can_read_project(id));
create policy projects_insert on public.projetos for insert to authenticated with check(
 created_by=(select auth.uid()) and ((select private.current_role())='admin' or
 ((select private.current_role())='manager' and department_id=(select private.current_department()))));
create policy projects_update on public.projetos for update to authenticated
 using(private.can_manage_project(id))
 with check((select private.current_role())='admin' or
 ((select private.current_role())='manager' and department_id=(select private.current_department())));
create policy projects_delete on public.projetos for delete to authenticated using(private.can_manage_project(id));
create policy members_read on public.project_members for select to authenticated using(
 (select private.current_role()) is not null and (profile_id=(select auth.uid()) or private.can_manage_project(projeto_id)));
create policy members_insert on public.project_members for insert to authenticated with check(
 private.can_manage_project(projeto_id) and exists(select 1 from public.profiles p where p.id=profile_id and p.active
 and ((select private.current_role())='admin' or p.department_id=(select private.current_department()))));
create policy members_delete on public.project_members for delete to authenticated using(private.can_manage_project(projeto_id));
revoke update on public.project_members from authenticated;

alter table public.apontamentos add column approval_status text not null default 'rascunho'
 check(approval_status in ('rascunho','enviado','aprovado','rejeitado'));
alter table public.apontamentos add column rejection_reason text;
alter table public.apontamentos add column reviewed_by uuid references public.profiles(id);
alter table public.apontamentos add column reviewed_at timestamptz;

create policy entries_read on public.apontamentos for select to authenticated using(
 (select private.current_role()) is not null and (profile_id=(select auth.uid()) or private.can_review_user(profile_id)));
create policy entries_insert on public.apontamentos for insert to authenticated with check(
 (select private.current_role()) is not null and profile_id=(select auth.uid()) and approval_status='rascunho');
create policy entries_update on public.apontamentos for update to authenticated
 using((select private.current_role()) is not null and (profile_id=(select auth.uid()) or private.can_review_user(profile_id)))
 with check((select private.current_role()) is not null and (profile_id=(select auth.uid()) or private.can_review_user(profile_id)));
create policy entries_delete on public.apontamentos for delete to authenticated using(
 (select private.current_role()) is not null and approval_status in ('rascunho','rejeitado')
 and (profile_id=(select auth.uid()) or (select private.current_role())='admin'));

create or replace function public.handle_new_profile() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 insert into public.profiles(id,full_name,active,role)
 values(new.id,coalesce(nullif(trim(new.raw_user_meta_data->>'nome'),''),
 nullif(trim(new.raw_user_meta_data->>'full_name'),''),'Novo funcionário'),false,'employee')
 on conflict(id) do nothing;
 return new;
end $$;

create or replace function public.checar_visivel_para_todos() returns trigger
language plpgsql security invoker set search_path='' as $$
begin
 if tg_op='UPDATE' and new.created_by is distinct from old.created_by then
  raise exception 'O criador não pode ser alterado';
 end if;
 if new.visivel_para_todos and (tg_op='INSERT' or not old.visivel_para_todos) and
 private.current_role() is distinct from 'admin' then
  raise exception 'Apenas administrador ativo pode compartilhar para todos';
 end if;
 new.updated_at:=now();
 return new;
end $$;

create or replace function public.checar_acesso_apontamento() returns trigger
language plpgsql security invoker set search_path='' as $$
declare project_client uuid; reviewer boolean;
begin
 if auth.uid() is null or private.current_role() is null then
  raise exception 'Usuário sem acesso ativo';
 end if;
 if tg_op='UPDATE' then
  if new.profile_id is distinct from old.profile_id then raise exception 'Titular não pode ser alterado'; end if;
  reviewer:=private.can_review_user(old.profile_id);
  if old.approval_status='aprovado' then
   if private.current_role()<>'admin' or new.approval_status<>'rascunho' or
      (to_jsonb(new)-array['approval_status','reviewed_by','reviewed_at','rejection_reason'])
      is distinct from (to_jsonb(old)-array['approval_status','reviewed_by','reviewed_at','rejection_reason'])
   then raise exception 'Reabra o registro aprovado antes de editar'; end if;
   new.reviewed_by:=null; new.reviewed_at:=null; new.rejection_reason:=null;
  elsif new.approval_status in ('aprovado','rejeitado') and new.approval_status is distinct from old.approval_status then
   if not reviewer or old.approval_status<>'enviado' then raise exception 'Revisão não autorizada'; end if;
   if (to_jsonb(new)-array['approval_status','reviewed_by','reviewed_at','rejection_reason'])
      is distinct from (to_jsonb(old)-array['approval_status','reviewed_by','reviewed_at','rejection_reason'])
   then raise exception 'Revisão não pode alterar os dados da atividade'; end if;
   if new.approval_status='rejeitado' and nullif(trim(new.rejection_reason),'') is null
   then raise exception 'Informe o motivo da rejeição'; end if;
   new.reviewed_by:=auth.uid();new.reviewed_at:=now();
  else
   if old.approval_status='enviado' then raise exception 'Registro enviado está bloqueado para edição'; end if;
   if new.profile_id<>auth.uid() and private.current_role()<>'admin' then raise exception 'Somente o titular ou administrador pode editar'; end if;
   if new.approval_status not in ('rascunho','enviado','rejeitado') then raise exception 'Transição inválida'; end if;
   new.reviewed_by:=old.reviewed_by;new.reviewed_at:=old.reviewed_at;new.rejection_reason:=old.rejection_reason;
  end if;
 else
  new.reviewed_by:=null;new.reviewed_at:=null;new.rejection_reason:=null;
 end if;
 if new.approval_status='enviado' and new.status<>'finalizado' then raise exception 'Finalize antes de enviar'; end if;
 if new.projeto_id is not null then
  select cliente_id into project_client from public.projetos where id=new.projeto_id;
  if project_client is null then raise exception 'Projeto inexistente ou sem acesso'; end if;
  if new.cliente_id is null then new.cliente_id:=project_client;
  elsif new.cliente_id<>project_client then raise exception 'Cliente não corresponde ao projeto'; end if;
 end if;
 if new.cliente_id is not null and not private.can_read_client(new.cliente_id) then raise exception 'Cliente sem acesso'; end if;
 return new;
end $$;

create or replace function public.calcular_horas_apontamento() returns trigger
language plpgsql security invoker set search_path='' as $$
begin
 if new.modo='ponto' then
  if new.status='finalizado' then
   if new.hora_inicio is null or new.hora_fim is null or new.hora_fim<=new.hora_inicio then
    raise exception 'Intervalo de tempo inválido';
   end if;
   new.horas_gastas:=extract(epoch from(new.hora_fim-new.hora_inicio))/3600.0;
  else new.horas_gastas:=null;
  end if;
 end if;
 return new;
end $$;
drop trigger trg_calcular_horas on public.apontamentos;
create trigger trg_calcular_horas before insert or update on public.apontamentos for each row execute function public.calcular_horas_apontamento();

create or replace function public.finalizar_apontamento(apontamento_id uuid) returns public.apontamentos
language plpgsql security invoker set search_path='' as $$
declare resultado public.apontamentos;
begin
 if auth.uid() is null or private.current_role() is null then raise exception 'Usuário sem acesso ativo'; end if;
 update public.apontamentos set hora_fim=now(),status='finalizado'
 where id=apontamento_id and profile_id=auth.uid() and status='em_andamento' and modo='ponto'
 returning * into resultado;
 if not found then raise exception 'Apontamento não encontrado ou não disponível para finalizar'; end if;
 return resultado;
end $$;
alter table public.clientes add constraint cliente_nome_valido check(length(trim(nome))>0);
alter table public.projetos add constraint projeto_nome_valido check(length(trim(nome))>0);
alter table public.projetos add constraint projeto_status_valido check(status is not null and status in ('em_andamento','pausado','concluido'));
alter table public.projetos add constraint projeto_datas_validas check(data_fim is null or data_inicio is null or data_fim>=data_inicio);
alter table public.apontamentos add constraint apontamento_modo_valido check(modo in ('manual','ponto'));
alter table public.apontamentos add constraint apontamento_status_valido check(status in ('em_andamento','pausado','finalizado'));
alter table public.apontamentos add constraint apontamento_horas_validas check(horas_gastas is null or (horas_gastas>=0 and horas_gastas<'Infinity'::numeric));
alter table public.apontamentos add constraint apontamento_finalizado_com_horas check(status<>'finalizado' or (horas_gastas is not null and horas_gastas>0));
alter table public.apontamentos add constraint apontamento_intervalo_valido check(hora_fim is null or (hora_inicio is not null and hora_fim>hora_inicio));
alter table public.apontamentos add constraint apontamento_manual_finalizado check(modo<>'manual' or status='finalizado');
alter table public.apontamentos add constraint apontamento_aberto_sem_fim check(status='finalizado' or hora_fim is null);
drop index public.idx_apontamento_unico_em_andamento;
create unique index idx_apontamento_unico_aberto on public.apontamentos(profile_id) where status in ('em_andamento','pausado');

-- Protect historical references from cascade deletion.
alter table public.projetos drop constraint projetos_cliente_id_fkey;
alter table public.projetos add constraint projetos_cliente_id_fkey foreign key(cliente_id) references public.clientes(id) on delete restrict;
alter table public.apontamentos drop constraint apontamentos_cliente_id_fkey;
alter table public.apontamentos add constraint apontamentos_cliente_id_fkey foreign key(cliente_id) references public.clientes(id) on delete restrict;
alter table public.apontamentos drop constraint apontamentos_projeto_id_fkey;
alter table public.apontamentos add constraint apontamentos_projeto_id_fkey foreign key(projeto_id) references public.projetos(id) on delete restrict;

create index on public.apontamentos(profile_id,data);
create index on public.apontamentos(cliente_id);
create index on public.apontamentos(projeto_id);
create index on public.apontamentos(reviewed_by);
create index on public.profiles(department_id);
create index on public.clientes(created_by);
create index on public.projetos(created_by);
create index on public.projetos(department_id);
create index on public.project_members(profile_id);

revoke all on function public.calcular_horas_apontamento(),public.handle_new_profile(),
 public.checar_visivel_para_todos(),public.checar_acesso_apontamento(),public.rls_auto_enable(),
 public.finalizar_apontamento(uuid) from public,anon,authenticated;
grant execute on function public.finalizar_apontamento(uuid) to authenticated;
