begin;

-- Migration 1/4: personal project schema and creator-only access.
-- The old CHECK rejects 'pendente': drop it transactionally before converting,
-- then install/validate the replacement. No IDs or business rows are recreated.
alter table public.projetos alter column cliente_id drop not null;
alter table public.projetos
 add column empresa_id uuid references public.empresas(id),
 add column cover_key text,
 add column archived_at timestamptz;

create table public.project_status_events (
 id uuid primary key default gen_random_uuid(),
 projeto_id uuid not null references public.projetos(id) on delete cascade,
 estado_anterior text not null,
 estado_novo text not null,
 occurred_at timestamptz not null default now(),
 changed_by uuid default auth.uid() references public.profiles(id),
 archived_at_anterior timestamptz,
 archived_at_novo timestamptz
);
alter table public.project_status_events enable row level security;
revoke all on public.project_status_events from public,anon,authenticated;
grant select on public.project_status_events to authenticated;

-- Internal trigger writer: clients can read their history but cannot forge,
-- alter or remove audit rows. The UPDATE itself remains protected by RLS.
create function private.record_project_status_event() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 insert into public.project_status_events(
  projeto_id,estado_anterior,estado_novo,changed_by,archived_at_anterior,archived_at_novo
 ) values(new.id,old.status,new.status,auth.uid(),old.archived_at,new.archived_at);
 return new;
end $$;
revoke all on function private.record_project_status_event() from public,anon,authenticated;
create trigger trg_project_status_event after update on public.projetos
 for each row when(old.status is distinct from new.status or old.archived_at is distinct from new.archived_at)
 execute function private.record_project_status_event();

alter table public.projetos drop constraint projeto_status_valido;
-- The trigger above also audits this backfill; changed_by is NULL for a
-- migration without a user session, rather than inventing an actor.
update public.projetos set status='pendente' where status='pausado';
alter table public.projetos add constraint projeto_status_valido
 check(status is not null and status in('pendente','em_andamento','concluido'));
alter table public.projetos alter column status set default 'pendente';
-- projeto_nome_valido and projeto_datas_validas are deliberately preserved.

create or replace function private.can_read_project(pid uuid) returns boolean
language sql stable security definer set search_path='' as $$
 select auth.uid() is not null and exists(
  select 1 from public.profiles me join public.projetos p on p.id=pid
  where me.id=auth.uid() and me.active and p.created_by=me.id)
$$;
create or replace function private.can_manage_project(pid uuid) returns boolean
language sql stable security definer set search_path='' as $$
 select auth.uid() is not null and exists(
  select 1 from public.profiles me join public.projetos p on p.id=pid
  where me.id=auth.uid() and me.active and p.created_by=me.id)
$$;
revoke all on function private.can_read_project(uuid),private.can_manage_project(uuid) from public,anon;
grant execute on function private.can_read_project(uuid),private.can_manage_project(uuid) to authenticated;

do $$
declare policy_ record;
begin
 for policy_ in select policyname from pg_policies where schemaname='public' and tablename='projetos'
 loop execute format('drop policy %I on public.projetos',policy_.policyname); end loop;
end $$;
alter table public.projetos enable row level security;
revoke all on public.projetos from public,anon,authenticated;
grant select,insert,update,delete on public.projetos to authenticated;
create policy projects_read on public.projetos for select to authenticated
 using((select private.current_role()) is not null and created_by=(select auth.uid()));
create policy projects_insert on public.projetos for insert to authenticated
 with check((select private.current_role()) is not null and created_by=(select auth.uid()));
create policy projects_update on public.projetos for update to authenticated
 using((select private.current_role()) is not null and created_by=(select auth.uid()))
 with check((select private.current_role()) is not null and created_by=(select auth.uid()));
create policy projects_delete on public.projetos for delete to authenticated
 using((select private.current_role()) is not null and created_by=(select auth.uid()));
create policy project_status_events_read on public.project_status_events for select to authenticated
 using(private.can_read_project(projeto_id));

-- Existing project_members/visivel_para_todos data is retained. Neither helper
-- grants access through those fields anymore. can_read_client remains intact:
-- its project-derived branch now follows creator-only project access.

create index idx_projetos_owner_archive_updated
 on public.projetos(created_by,archived_at,updated_at);
create index idx_apontamentos_owner_project_day
 on public.apontamentos(profile_id,projeto_id,data);
create index idx_project_status_events_project_time
 on public.project_status_events(projeto_id,occurred_at);



-- Preserve all unrelated time-entry validation branches from the latest migration.
-- Corrige uma invariante que se quebrava sozinha.
--
-- A migração anterior exigia que a largura da janela (hora_fim - hora_inicio)
-- fosse igual a horas_gastas. Mas a duração de um registro de coleta CRESCE ao
-- longo do dia: o primeiro ramo desta mesma função aceita
-- `new.horas_gastas >= old.horas_gastas` sincronizando com
-- activity_daily.confirmed_seconds. Depois de o titular fixar o horário, o
-- coletor soma mais tempo, a janela fica parada e a igualdade passa a falhar —
-- travando qualquer edição do registro, inclusive só trocar a empresa.
--
-- Caso real observado: horas_gastas=2.0862 h contra janela de 1.8068 h.
--
-- A exigência também não fazia sentido no domínio: o tempo detectado tem
-- intervalos ociosos, então 2h05 de trabalho não cabem num bloco contínuo de
-- 2h05. A janela responde QUANDO se trabalhou; horas_gastas responde QUANTO.
-- São fatos distintos e não precisam concordar.
--
-- Segue imutável o que importa: horas_gastas não muda por esta exceção.
create or replace function public.checar_acesso_apontamento() returns trigger
language plpgsql security invoker set search_path='' as $$
declare project_client uuid; reviewer boolean; daily public.activity_daily;
begin
 if auth.uid() is null or private.current_role() is null then
  raise exception 'Usuário sem acesso ativo';
 end if;
 if tg_op='UPDATE' then
  if new.profile_id is distinct from old.profile_id then raise exception 'Titular não pode ser alterado'; end if;
  reviewer:=private.can_review_user(old.profile_id);
  if old.approval_status='aprovado' then
   -- Preserva a sincronização da coleta automática já permitida pela função vigente.
   select * into daily from public.activity_daily where apontamento_id=old.id;
   if found and old.profile_id=auth.uid() and daily.profile_id=auth.uid()
      and new.horas_gastas>=old.horas_gastas
      and abs(new.horas_gastas-daily.confirmed_seconds/3600)<0.00000001
      and new.descricao=daily.review_label and new.data=daily.day
      and (to_jsonb(new)-array['horas_gastas','descricao','updated_at'])
          = (to_jsonb(old)-array['horas_gastas','descricao','updated_at']) then return new; end if;
   -- Exceção: titular ajustando janela de horário e/ou classificação.
   if new.profile_id=auth.uid()
      and new.approval_status=old.approval_status
      and (to_jsonb(new)-array['hora_inicio','hora_fim','horas_gastas','empresa_id','cliente_id','tipo'])
          is not distinct from (to_jsonb(old)-array['hora_inicio','hora_fim','horas_gastas','empresa_id','cliente_id','tipo'])
   then
    if new.horas_gastas is distinct from old.horas_gastas then raise exception 'A duração total não pode mudar; apenas o horário'; end if;
    if (new.hora_inicio is null)<>(new.hora_fim is null) then raise exception 'Informe início e fim juntos'; end if;
    if new.hora_inicio is not null and new.hora_fim<=new.hora_inicio
     then raise exception 'O fim precisa ser depois do início'; end if;
    new.reviewed_by:=old.reviewed_by;new.reviewed_at:=old.reviewed_at;new.rejection_reason:=old.rejection_reason;
   elsif private.current_role()<>'admin' or new.approval_status<>'rascunho' or
      (to_jsonb(new)-array['approval_status','reviewed_by','reviewed_at','rejection_reason'])
      is distinct from (to_jsonb(old)-array['approval_status','reviewed_by','reviewed_at','rejection_reason'])
   then raise exception 'Reabra o registro aprovado antes de editar';
   else
    new.reviewed_by:=null; new.reviewed_at:=null; new.rejection_reason:=null;
   end if;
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
 -- Approval-only updates must not SELECT a project hidden from the reviewer.
 if new.projeto_id is not null and (tg_op='INSERT' or new.projeto_id is distinct from old.projeto_id) then
  select cliente_id into project_client from public.projetos where id=new.projeto_id;
  if not found then raise exception 'Projeto inexistente ou sem acesso'; end if;
  if project_client is not null then
   if new.cliente_id is null then new.cliente_id:=project_client;
   elsif new.cliente_id<>project_client then raise exception 'Cliente não corresponde ao projeto'; end if;
  end if;
 end if;
 if new.cliente_id is not null and not private.can_read_client(new.cliente_id) then raise exception 'Cliente sem acesso'; end if;
 return new;
end $$;
create or replace function public.confirm_daily_activity(p_day date,p_context_key text,p_title text,p_projeto_id uuid default null)
returns uuid language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); activity public.activity_daily; clean_title text:=nullif(btrim(p_title),''); project_client uuid; entry_id uuid;
begin
 if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
 if p_day is null or p_context_key is null or clean_title is null or length(clean_title)>160 then raise exception 'Título inválido'; end if;
 select * into activity from public.activity_daily where profile_id=uid and day=p_day and context_key=p_context_key for update;
 if not found then raise exception 'Registro diário não encontrado'; end if;
 if activity.detected_seconds<=activity.confirmed_seconds then raise exception 'Não há tempo novo para confirmar'; end if;
 if activity.apontamento_id is not null then
  if p_projeto_id is distinct from activity.projeto_id then raise exception 'Projeto já definido para este apontamento'; end if;
  update public.activity_daily set confirmed_seconds=detected_seconds,review_label=clean_title,updated_at=now()
   where profile_id=uid and day=p_day and context_key=p_context_key;
  update public.apontamentos set horas_gastas=activity.detected_seconds/3600,descricao=clean_title
   where id=activity.apontamento_id and profile_id=uid and data=p_day and approval_status='aprovado';
  if not found then raise exception 'Apontamento oficial não encontrado'; end if;
  return activity.apontamento_id;
 end if;
 if p_projeto_id is not null then
  if not private.can_read_project(p_projeto_id) then raise exception 'Projeto sem acesso'; end if;
  select cliente_id into project_client from public.projetos where id=p_projeto_id and status='em_andamento';
  if not found then raise exception 'Projeto indisponível'; end if;
 end if;
 insert into public.apontamentos(profile_id,cliente_id,projeto_id,data,descricao,horas_gastas,modo,status,approval_status,tipo)
 values(uid,project_client,p_projeto_id,p_day,clean_title,activity.detected_seconds/3600,'manual','finalizado','aprovado',
  case when p_projeto_id is null then 'interno' else 'projeto' end)
 returning id into entry_id;
 update public.activity_daily set confirmed_seconds=detected_seconds,review_label=clean_title,
  apontamento_id=entry_id,projeto_id=p_projeto_id,updated_at=now()
 where profile_id=uid and day=p_day and context_key=p_context_key;
 return entry_id;
end $$;
create or replace function public.create_manual_activity(
  p_day date, p_minutes integer, p_projeto_id uuid, p_atividade text
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  cid uuid;
  entry uuid;
  clean text := nullif(btrim(p_atividade), '');
begin
  if uid is null or private.current_role() is null then
    raise exception 'Acesso inativo';
  end if;
  if p_day is null
     or p_day > (now() at time zone 'America/Sao_Paulo')::date
     or p_minutes is null or p_minutes < 1 or p_minutes > 1440
     or clean is null or length(clean) > 160 then
    raise exception 'Informe data, duração e atividade válida';
  end if;
  if p_projeto_id is not null then
    if not private.can_read_project(p_projeto_id) then
      raise exception 'Projeto sem acesso';
    end if;
    select cliente_id into cid from public.projetos
    where id = p_projeto_id and status = 'em_andamento';
    if not found then raise exception 'Projeto indisponível'; end if;
  end if;
  insert into public.apontamentos(
    profile_id, cliente_id, projeto_id, data, descricao,
    horas_gastas, modo, status, approval_status, tipo
  ) values(
    uid, cid, p_projeto_id, p_day, clean, p_minutes / 60.0,
    'manual', 'finalizado', 'aprovado',
    case when p_projeto_id is null then 'interno' else 'projeto' end
  ) returning id into entry;
  return entry;
end;
$$;
revoke all on function public.create_manual_activity(date,integer,uuid,text)
  from public, anon, authenticated;
grant execute on function public.create_manual_activity(date,integer,uuid,text)
  to authenticated;
create or replace function public.create_gap_activity(
  p_day date, p_minutes integer, p_projeto_id uuid,
  p_atividade text, p_gap_id text
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  cid uuid;
  entry uuid;
  existing uuid;
  clean text := nullif(btrim(p_atividade), '');
begin
  if uid is null or private.current_role() is null then
    raise exception 'Acesso inativo';
  end if;
  if p_gap_id is null or p_gap_id !~ '^[a-f0-9]{64}$'
     or p_day is null
     or p_day > (now() at time zone 'America/Sao_Paulo')::date
     or p_minutes is null or p_minutes < 1 or p_minutes > 1440
     or clean is null or length(clean) > 160 then
    raise exception 'Informe data, duração, atividade e lacuna válidas';
  end if;
  if p_projeto_id is not null then
    if not private.can_read_project(p_projeto_id) then
      raise exception 'Projeto sem acesso';
    end if;
    select cliente_id into cid from public.projetos
    where id=p_projeto_id and status='em_andamento';
    if not found then raise exception 'Projeto indisponível'; end if;
  end if;
  select id into existing from public.apontamentos
  where profile_id=uid and source_gap_id=p_gap_id;
  if existing is not null then return existing; end if;
  insert into public.apontamentos(
    profile_id,cliente_id,projeto_id,data,descricao,horas_gastas,
    modo,status,approval_status,tipo,source_gap_id
  ) values(
    uid,cid,p_projeto_id,p_day,clean,p_minutes / 60.0,
    'manual','finalizado','aprovado',
    case when p_projeto_id is null then 'interno' else 'projeto' end,
    p_gap_id
  ) returning id into entry;
  return entry;
exception when unique_violation then
  select id into existing from public.apontamentos
  where profile_id=uid and source_gap_id=p_gap_id;
  if existing is null then raise; end if;
  return existing;
end;
$$;

revoke all on function public.create_gap_activity(date,integer,uuid,text,text)
  from public,anon,authenticated;
grant execute on function public.create_gap_activity(date,integer,uuid,text,text)
  to authenticated;
create or replace function public.confirm_activity_suggestion(p_minute_start timestamptz,p_context_key text,p_projeto_id uuid,p_atividade text)
returns uuid language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); suggestion public.activity_suggestions; project_client uuid; entry_id uuid; clean_activity text;
begin
 if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
 if p_minute_start is null or p_context_key is null then raise exception 'Informe a sugestão'; end if;
 select * into suggestion from public.activity_suggestions
 where profile_id=uid and minute_start=p_minute_start and context_key=p_context_key for update;
 if not found then raise exception 'Sugestão não encontrada'; end if;
 if suggestion.state<>'sugerido' then raise exception 'Sugestão já confirmada'; end if;
 clean_activity:=coalesce(nullif(btrim(p_atividade),''),suggestion.context_label);
 if length(clean_activity)>160 then raise exception 'Atividade muito longa'; end if;
 if p_projeto_id is not null then
  if not private.can_read_project(p_projeto_id) then raise exception 'Projeto sem acesso'; end if;
  select cliente_id into project_client from public.projetos where id=p_projeto_id and status='em_andamento';
  if not found then raise exception 'Projeto indisponível'; end if;
 end if;
 insert into public.apontamentos(profile_id,cliente_id,projeto_id,data,descricao,horas_gastas,modo,status,approval_status,tipo)
 values(uid,project_client,p_projeto_id,(suggestion.minute_start at time zone 'America/Sao_Paulo')::date,
 clean_activity,suggestion.active_seconds/3600,'manual','finalizado','rascunho',
 case when p_projeto_id is null then 'interno' else 'projeto' end)
 returning id into entry_id;
 update public.apontamentos set approval_status='enviado' where id=entry_id;
 update public.activity_suggestions set state='confirmado',projeto_id=p_projeto_id,atividade=clean_activity,
 apontamento_id=entry_id,reviewed_at=now()
 where profile_id=uid and minute_start=p_minute_start and context_key=p_context_key;
 return entry_id;
end $$;
revoke all on function public.confirm_activity_suggestion(timestamptz,text,uuid,text) from public,anon;
grant execute on function public.confirm_activity_suggestion(timestamptz,text,uuid,text) to authenticated;



-- Keep invoker RLS and include a project even when it has no client.
create or replace view public.vw_horas_por_projeto with(security_invoker=true) as
 select p.id as projeto_id,p.nome as projeto_nome,c.nome as cliente_nome,sum(a.horas_gastas) as total_horas
 from public.apontamentos a join public.projetos p on p.id=a.projeto_id
 left join public.clientes c on c.id=p.cliente_id
 where a.status='finalizado'
 group by p.id,p.nome,c.nome;
revoke all on public.vw_horas_por_projeto from public,anon,authenticated;
grant select on public.vw_horas_por_projeto to authenticated;

commit;

