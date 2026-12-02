begin;
-- Captured evidence and timer receipts remain the source of truth for measured
-- time. Official records are editable projections, with an additive correction.
alter table public.apontamentos add column record_revision integer not null default 0 check(record_revision>=0);
alter table public.project_activity_buckets add column registered_at timestamptz;
alter table public.project_activity_buckets drop constraint project_activity_buckets_check;
alter table public.project_activity_buckets add constraint project_activity_buckets_check check(
 projeto_id is not null or apontamento_id is null or registered_at is not null);
create table private.record_edits(
 entry_id uuid primary key references public.apontamentos(id) on delete cascade,
 profile_id uuid not null references public.profiles(id),
 original_record jsonb not null,
 duration_delta numeric not null default 0,
 last_source_seconds numeric not null,
 created_at timestamptz not null default now()
);
create table private.record_edit_events(
 id bigint generated always as identity primary key,
 entry_id uuid not null, profile_id uuid not null,
 before_record jsonb not null, after_record jsonb not null,
 occurred_at timestamptz not null default now()
);
create table private.record_edit_write_context(
 transaction_id bigint not null, entry_id uuid not null, profile_id uuid not null,
 primary key(transaction_id,entry_id)
);
revoke all on private.record_edits,private.record_edit_events,private.record_edit_write_context from public,anon,authenticated;
create function private.can_write_record(p_id uuid,p_profile uuid) returns boolean
language sql stable security definer set search_path='' as $f$
 select exists(select 1 from private.record_edit_write_context c join public.profiles p on p.id=c.profile_id and p.active
 where c.transaction_id=txid_current() and c.entry_id=p_id and c.profile_id=p_profile)
$f$;
revoke all on function private.can_write_record(uuid,uuid) from public,anon;
grant execute on function private.can_write_record(uuid,uuid) to authenticated;

create function private.guard_record_revision() returns trigger
language plpgsql security definer set search_path='' as $f$
begin
 if tg_op='INSERT' then
  if new.record_revision<>0 and not private.can_write_record(new.id,new.profile_id) then raise exception 'Revisão reservada ao editor';end if;
 elsif private.can_write_record(old.id,old.profile_id) then
  if (to_jsonb(new)-array['descricao','detalhe','data','hora_inicio','hora_fim','horas_gastas',
   'projeto_id','cliente_id','empresa_id','tipo','timer_seconds','record_revision','updated_at'])
   is distinct from (to_jsonb(old)-array['descricao','detalhe','data','hora_inicio','hora_fim','horas_gastas',
   'projeto_id','cliente_id','empresa_id','tipo','timer_seconds','record_revision','updated_at'])
  then raise exception 'O editor não pode alterar a origem ou aprovação do registro';end if;
 elsif new.record_revision<>old.record_revision then raise exception 'Revisão reservada ao editor';
 elsif old.record_revision>0 and not private.can_adjust_timer_entry(old.id)
  and (to_jsonb(new)-array['approval_status','reviewed_by','reviewed_at','rejection_reason','updated_at'])
   is distinct from (to_jsonb(old)-array['approval_status','reviewed_by','reviewed_at','rejection_reason','updated_at'])
 then raise exception 'Use Editar registro para alterar este apontamento';end if;
 return new;
end $f$;
create trigger trg_00_record_revision before insert or update on public.apontamentos
 for each row execute function private.guard_record_revision();

alter table public.apontamentos drop constraint timer_session_is_manual_project;
alter table public.apontamentos add constraint timer_session_is_manual_project check(
 timer_session_id is null or (modo='ponto' and capture_bucket_id is null
 and (projeto_id is not null or (status='finalizado' and record_revision>0))));
alter table public.apontamentos drop constraint apontamento_finalizado_com_horas;
alter table public.apontamentos add constraint apontamento_finalizado_com_horas check(
 status<>'finalizado' or (horas_gastas is not null and
 (horas_gastas>0 or (horas_gastas=0 and (capture_bucket_id is not null or record_revision>0)))));

create function private.record_source_seconds(p_entry uuid) returns numeric
language sql stable security definer set search_path='' as $f$
 select coalesce(
 (select accounted_seconds from public.project_activity_buckets where apontamento_id=p_entry),
 (select confirmed_seconds from public.activity_daily where apontamento_id=p_entry),
 (select sum(seconds) from public.activity_allocations where apontamento_id=p_entry),
 (select seconds from public.activity_capture_splits where child_entry_id=p_entry),
 (select last_source_seconds from private.record_edits re where re.entry_id=p_entry),
 (select horas_gastas*3600 from public.apontamentos where id=p_entry),0)
$f$;
revoke all on function private.record_source_seconds(uuid) from public,anon,authenticated;

create function private.sync_edited_record(p_entry uuid) returns void
language plpgsql security definer set search_path='' as $f$
declare e public.apontamentos; correction private.record_edits; source_seconds numeric; official_seconds numeric;
begin
 select * into correction from private.record_edits re where re.entry_id=p_entry;
 if not found then raise exception 'Registro sem ajuste';end if;
 perform pg_advisory_xact_lock(hashtextextended(correction.profile_id::text,0));
 select * into e from public.apontamentos where id=p_entry and profile_id=correction.profile_id for update;
 if not found or e.status<>'finalizado' or e.modo<>'manual' then raise exception 'Origem do registro ajustado inválida';end if;
 source_seconds:=private.record_source_seconds(e.id);
 official_seconds:=greatest(0,source_seconds+correction.duration_delta);
 update private.record_edits set last_source_seconds=source_seconds where entry_id=e.id;
 if abs(e.horas_gastas*3600-official_seconds)<0.000001 then return;end if;
 insert into private.record_edit_write_context values(txid_current(),e.id,e.profile_id);
 update public.apontamentos set horas_gastas=official_seconds/3600,record_revision=record_revision+1 where id=e.id;
 delete from private.record_edit_write_context where transaction_id=txid_current() and entry_id=e.id;
end $f$;
revoke all on function private.sync_edited_record(uuid) from public,anon,authenticated;

create function private.editar_registro_completo(p_entry_id uuid,p_fields jsonb,p_expected_revision integer)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare
 uid uuid:=auth.uid(); e public.apontamentos; saved public.apontamentos;
 title_ text; detail_ text; day_ date; seconds_ numeric; start_ timestamptz; end_ timestamptz;
 project_ uuid; client_ uuid; company_ uuid; source_seconds numeric; session_receipt jsonb; debits jsonb;
begin
 if uid is null or private.current_role() is null then raise exception 'Acesso inativo';end if;
 if p_fields is null or jsonb_typeof(p_fields)<>'object'
  or not(p_fields ?& array['descricao','data','seconds'])
  or exists(select 1 from jsonb_object_keys(p_fields) k where k<>all(array[
    'descricao','detalhe','data','seconds','hora_inicio','hora_fim','projeto_id','cliente_id','empresa_id']))
 then raise exception 'Campos de edição inválidos';end if;
 title_:=nullif(btrim(p_fields->>'descricao'),'');detail_:=nullif(btrim(p_fields->>'detalhe'),'');
 day_:=(p_fields->>'data')::date; seconds_:=(p_fields->>'seconds')::numeric;
 start_:=(p_fields->>'hora_inicio')::timestamptz;end_:=(p_fields->>'hora_fim')::timestamptz;
 project_:=(p_fields->>'projeto_id')::uuid;client_:=(p_fields->>'cliente_id')::uuid;company_:=(p_fields->>'empresa_id')::uuid;
 if title_ is null or length(title_)>200 or length(coalesce(detail_,''))>2000
  or day_ is null or not isfinite(day_) or seconds_ is null or not(seconds_>0 and seconds_<=86400)
 then raise exception 'Informe atividade, data e duração entre 1 segundo e 24 horas';end if;
 if (start_ is null)<>(end_ is null) or (start_ is not null and
  (not isfinite(start_) or not isfinite(end_) or end_<=start_
   or (start_ at time zone 'America/Sao_Paulo')::date<>day_
   or ((end_-interval '1 microsecond') at time zone 'America/Sao_Paulo')::date<>day_))
 then raise exception 'Informe um intervalo válido dentro da data escolhida';end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
 select * into e from public.apontamentos where id=p_entry_id and profile_id=uid for update;
 if not found then raise exception 'Registro inexistente ou sem acesso';end if;
 if e.status<>'finalizado' then raise exception 'Pare o cronômetro antes de editar';end if;
 if p_expected_revision is null or e.record_revision<>p_expected_revision then
  raise exception using errcode='40001',message='Este registro recebeu alterações. Atualize a lista antes de editar novamente';end if;
 if project_ is not null and not private.can_read_project(project_) then raise exception 'Projeto sem acesso';end if;
 if client_ is not null and not private.can_read_client(client_) then raise exception 'Cliente sem acesso';end if;
 if company_ is not null and not private.can_read_empresa(company_) then raise exception 'Empresa sem acesso';end if;
 if e.evento_id is not null and client_ is distinct from (select cliente_id from public.eventos where id=e.evento_id)
 then raise exception 'Cliente não corresponde ao evento';end if;
 if e.modo='ponto' and (start_ is null or abs(seconds_-extract(epoch from(end_-start_)))>0.000001)
 then raise exception 'No cronômetro, a duração precisa corresponder ao início e fim';end if;
 source_seconds:=private.record_source_seconds(e.id);
 insert into private.record_edits(entry_id,profile_id,original_record,duration_delta,last_source_seconds)
 values(e.id,uid,to_jsonb(e),seconds_-source_seconds,source_seconds)
 on conflict(entry_id) do update set duration_delta=excluded.duration_delta,last_source_seconds=excluded.last_source_seconds;
 insert into private.record_edit_write_context values(txid_current(),e.id,uid);
 if e.modo='ponto' then
  insert into private.project_timer_write_context values(txid_current(),uid,e.id);
  debits:=private.discount_legacy_timer_capture(e.id,start_,end_);
 end if;
 update public.apontamentos set descricao=title_,detalhe=detail_,data=day_,hora_inicio=start_,hora_fim=end_,
  horas_gastas=seconds_/3600,projeto_id=project_,cliente_id=client_,empresa_id=company_,
  tipo=case when project_ is not null or client_ is not null then 'projeto' else 'interno' end,
  record_revision=record_revision+1
 where id=e.id returning * into saved;
 -- Keep the measured receipt intact, including sessions spanning midnight.
 -- The effective receipt explicitly describes the editable official projection.
 if e.timer_session_id is not null then
  select jsonb_build_object('updated_at',now(),'total_seconds',sum(horas_gastas*3600),
   'entries',jsonb_agg(jsonb_build_object('id',id,'data',data,'started_at',hora_inicio,'stopped_at',hora_fim,
   'seconds',horas_gastas*3600,'projeto_id',projeto_id) order by data,hora_inicio,id))
  into session_receipt from public.apontamentos where timer_session_id=e.timer_session_id and profile_id=uid;
  update public.project_timer_sessions set result=result||jsonb_build_object('official_adjustment',session_receipt)
   where id=e.timer_session_id and profile_id=uid;
 end if;
 insert into private.record_edit_events(entry_id,profile_id,before_record,after_record)
 values(e.id,uid,to_jsonb(e),to_jsonb(saved));
 delete from private.record_edit_write_context where transaction_id=txid_current() and entry_id=e.id;
 delete from private.project_timer_write_context where transaction_id=txid_current() and profile_id=uid;
 return to_jsonb(saved);
end $f$;
revoke all on function private.editar_registro_completo(uuid,jsonb,integer) from public,anon;
grant execute on function private.editar_registro_completo(uuid,jsonb,integer) to authenticated;
create function public.editar_registro_completo(p_entry_id uuid,p_fields jsonb,p_expected_revision integer)
returns jsonb language sql security invoker set search_path='' as $f$
 select private.editar_registro_completo(p_entry_id,p_fields,p_expected_revision)
$f$;
revoke all on function public.editar_registro_completo(uuid,jsonb,integer) from public,anon;
grant execute on function public.editar_registro_completo(uuid,jsonb,integer) to authenticated;

CREATE OR REPLACE FUNCTION public.checar_acesso_apontamento()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare project_client uuid; reviewer boolean; daily public.activity_daily; bucket public.project_activity_buckets;
begin
 if private.can_write_record(new.id,new.profile_id) then return new;end if;
 if private.is_device_bucket_sync(to_jsonb(new),case when tg_op='UPDATE' then to_jsonb(old) else null end) then return new;end if;
 if auth.uid() is null or private.current_role() is null then
  raise exception 'Usuário sem acesso ativo';
 end if;
 if (tg_op='INSERT' and new.capture_bucket_id is not null)
    or (tg_op='UPDATE' and new.capture_bucket_id is distinct from old.capture_bucket_id) then
  if not private.can_sync_project_bucket(new.id,new.capture_bucket_id) then
   raise exception 'Fonte de captura só pode ser vinculada pelo sincronizador'; end if;
 end if;
 if tg_op='UPDATE' and old.capture_bucket_id is not null
    and not private.can_sync_project_bucket(old.id,old.capture_bucket_id)
    and row(new.projeto_id,new.data,new.modo,new.status,new.approval_status,new.horas_gastas,new.descricao)
       is distinct from row(old.projeto_id,old.data,old.modo,old.status,old.approval_status,old.horas_gastas,old.descricao) then
  raise exception 'Registro calculado pelo bucket não pode ser reaberto ou reclassificado';
 end if;
 if tg_op='UPDATE' then
  if new.profile_id is distinct from old.profile_id then raise exception 'Titular não pode ser alterado'; end if;
  reviewer:=private.can_review_user(old.profile_id);
  -- Preserve the event/client consistency rule already present in production.
  if new.evento_id is not null then
   select cliente_id into project_client from public.eventos where id=new.evento_id;
   if not found then raise exception 'Evento inexistente';
   elsif new.cliente_id<>project_client then raise exception 'Cliente não corresponde ao evento'; end if;
  end if;
  
  if private.can_edit_activity_record(old.id)
     and old.profile_id=auth.uid() and old.approval_status='aprovado'
     and new.approval_status=old.approval_status and new.status=old.status and new.modo=old.modo
     and new.data=old.data and new.horas_gastas=old.horas_gastas
     and new.hora_inicio is not distinct from old.hora_inicio and new.hora_fim is not distinct from old.hora_fim
     and new.timer_session_id is not distinct from old.timer_session_id and new.capture_bucket_id is not distinct from old.capture_bucket_id
     and (to_jsonb(new)-array['descricao','detalhe','projeto_id','cliente_id','empresa_id','tipo','updated_at'])=(to_jsonb(old)-array['descricao','detalhe','projeto_id','cliente_id','empresa_id','tipo','updated_at'])
  then return new; end if;
  if old.approval_status='aprovado' then
   -- Transaction capability: only legacy capture reduction, preserving review.
   if private.can_adjust_timer_entry(old.id)
      and old.profile_id=auth.uid() and old.timer_session_id is null
      and old.capture_bucket_id is null and old.modo='manual' and old.status='finalizado'
      and new.horas_gastas>=0 and new.horas_gastas<=old.horas_gastas
      and (to_jsonb(new)-array['horas_gastas','updated_at'])
          = (to_jsonb(old)-array['horas_gastas','updated_at']) then return new; end if;
   -- The approved manual timer must match the receipt updated by this RPC.
   if private.can_adjust_timer_entry(old.id) and old.profile_id=auth.uid()
      and old.timer_session_id is not null and old.modo='ponto' and old.status='finalizado'
      and (to_jsonb(new)-array['hora_inicio','hora_fim','horas_gastas','data','timer_seconds','updated_at'])
          = (to_jsonb(old)-array['hora_inicio','hora_fim','horas_gastas','data','timer_seconds','updated_at'])
      and exists(select 1 from public.project_timer_sessions s where s.id=old.timer_session_id
       and s.profile_id=auth.uid() and s.started_at=new.hora_inicio and s.stopped_at=new.hora_fim
       and abs(new.horas_gastas-s.total_seconds/3600)<0.00000001
       and new.data=(s.started_at at time zone 'America/Sao_Paulo')::date)
   then return new; end if;
   -- Preserva a sincronização da coleta automática já permitida pela função vigente.
   select * into daily from public.activity_daily where apontamento_id=old.id;
   if found and old.profile_id=auth.uid() and daily.profile_id=auth.uid()
      and new.horas_gastas>=old.horas_gastas
      and abs(new.horas_gastas-daily.confirmed_seconds/3600)<0.00000001
      and new.descricao=daily.review_label and new.data=daily.day
      and (to_jsonb(new)-array['horas_gastas','descricao','updated_at'])
          = (to_jsonb(old)-array['horas_gastas','descricao','updated_at']) then return new; end if;
   -- Only a private transaction capability may synchronize a V2 bucket.
   select * into bucket from public.project_activity_buckets where id=old.capture_bucket_id
    and apontamento_id=old.id and profile_id=auth.uid();
   if found and private.can_sync_project_bucket(old.id,bucket.id)
      and new.profile_id=auth.uid() and new.projeto_id=bucket.projeto_id
      and new.data=bucket.day and new.descricao=bucket.review_label
      and abs(new.horas_gastas-bucket.accounted_seconds/3600)<0.00000001
      and (to_jsonb(new)-array['horas_gastas','descricao','updated_at'])
          = (to_jsonb(old)-array['horas_gastas','descricao','updated_at'])
   then return new; end if;
   -- Exceção: titular ajustando janela de horário e/ou classificação —
   -- projeto_id agora incluído: o destino inteiro (projeto/cliente/empresa/
   -- tipo) pode ser reclassificado depois de aprovado, não só cliente/
   -- empresa/tipo. A derivação/validação do novo projeto acontece mais
   -- abaixo, no bloco incondicional que já existia para INSERT.
   if new.profile_id=auth.uid()
      and new.approval_status=old.approval_status
      and (to_jsonb(new)-array['hora_inicio','hora_fim','horas_gastas','empresa_id','cliente_id','tipo','projeto_id'])
          is not distinct from (to_jsonb(old)-array['hora_inicio','hora_fim','horas_gastas','empresa_id','cliente_id','tipo','projeto_id'])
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
   if old.approval_status='enviado' and not (private.can_adjust_timer_entry(old.id)
      and old.profile_id=auth.uid() and old.timer_session_id is null
      and old.capture_bucket_id is null and old.modo='manual' and old.status='finalizado'
      and new.horas_gastas>=0 and new.horas_gastas<=old.horas_gastas
      and (to_jsonb(new)-array['horas_gastas','updated_at'])
          = (to_jsonb(old)-array['horas_gastas','updated_at'])) then raise exception 'Registro enviado está bloqueado para edição'; end if;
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
end $function$
;

CREATE OR REPLACE FUNCTION private.guard_activity_allocation_entry()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 if private.can_write_record(new.id,new.profile_id) then return new;end if;
 if private.can_adjust_timer_entry(old.id) and old.profile_id=auth.uid()
  and new.horas_gastas>=0 and new.horas_gastas<=old.horas_gastas
  and (to_jsonb(new)-array['horas_gastas','updated_at'])=(to_jsonb(old)-array['horas_gastas','updated_at'])
  and exists(select 1 from public.activity_allocations a where a.apontamento_id=old.id
   and a.profile_id=auth.uid() and abs(new.horas_gastas-a.seconds/3600)<0.00000001)
 then return new; end if;
 if exists(select 1 from public.activity_allocations where apontamento_id=old.id) and
  row(new.profile_id,new.data,new.horas_gastas,new.descricao,new.modo,new.status,new.approval_status,new.projeto_id,new.cliente_id,new.empresa_id)
  is distinct from row(old.profile_id,old.data,old.horas_gastas,old.descricao,old.modo,old.status,old.approval_status,old.projeto_id,old.cliente_id,old.empresa_id) then
  raise exception 'Apontamento calculado pela alocação não pode ser reaberto ou alterado; use as alocações'; end if;
 return new;
end $function$
;

CREATE OR REPLACE FUNCTION private.reconcile_activity_segments(p_profile uuid, p_device uuid, p_days date[])
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
 timers tstzmultirange; b public.project_activity_buckets; entry_id uuid; cid uuid;
begin
 if p_profile is distinct from auth.uid() or private.current_role() is null then raise exception 'Acesso inativo'; end if;
 perform pg_advisory_xact_lock(hashtextextended(p_profile::text,0));
 if coalesce(cardinality(p_days),0)=0 then return; end if;
 select coalesce(range_agg(tstzrange(a.hora_inicio,
   case when a.status='em_andamento' then null else a.hora_fim end,'[)')),'{}'::tstzmultirange)
 into timers from public.apontamentos a
 where a.profile_id=p_profile and a.modo='ponto' and a.capture_bucket_id is null
  and a.hora_inicio is not null
  and (a.status='em_andamento' or (a.status='finalizado' and a.hora_fim is not null))
  and exists(select 1 from unnest(p_days) d where tstzrange(a.hora_inicio,
   case when a.status='em_andamento' then null else a.hora_fim end,'[)') &&
   tstzrange(d::timestamp at time zone 'America/Sao_Paulo',(d+1)::timestamp at time zone 'America/Sao_Paulo','[)'));
 update public.activity_capture_segments s set
  accounted_intervals=s.raw_active_intervals-timers,
  accounted_seconds=coalesce((select sum(extract(epoch from(upper(r)-lower(r))))
   from unnest(s.raw_active_intervals-timers) r),0)
 where s.profile_id=p_profile and s.device_id=p_device
  and exists(select 1 from unnest(p_days) d where s.raw_interval &&
   tstzrange(d::timestamp at time zone 'America/Sao_Paulo',(d+1)::timestamp at time zone 'America/Sao_Paulo','[)'));

 update public.project_activity_buckets set accounted_seconds=0,updated_at=now()
 where profile_id=p_profile and device_id=p_device and day=any(p_days);
 with slices as (
  select s.*,d as day,tstzrange(d::timestamp at time zone 'America/Sao_Paulo',
    (d+1)::timestamp at time zone 'America/Sao_Paulo','[)') as day_range
  from public.activity_capture_segments s cross join unnest(p_days) d
  where s.profile_id=p_profile and s.device_id=p_device and s.raw_interval &&
    tstzrange(d::timestamp at time zone 'America/Sao_Paulo',(d+1)::timestamp at time zone 'America/Sao_Paulo','[)')
 ), totals as (
  select projeto_id,cliente_id,day,context_key,
   (array_agg(context_label order by evidence_captured_at desc,segment_id))[1] as label,
   sum(coalesce((select sum(extract(epoch from(upper(r)-lower(r))))
    from unnest(accounted_intervals*tstzmultirange(day_range)) r),0)) as seconds
  from slices group by projeto_id,cliente_id,day,context_key
 )
 insert into public.project_activity_buckets(profile_id,device_id,day,projeto_id,cliente_id,context_key,review_label,accounted_seconds)
 select p_profile,p_device,day,projeto_id,cliente_id,context_key,label,seconds from totals
 on conflict(profile_id,device_id,day,projeto_id,cliente_id,context_key) do update set
  review_label=excluded.review_label,accounted_seconds=excluded.accounted_seconds,updated_at=now();

 for b in select * from public.project_activity_buckets
  where profile_id=p_profile and device_id=p_device and day=any(p_days) and (projeto_id is not null or apontamento_id is not null) order by id
 loop
  if b.apontamento_id is null and b.accounted_seconds=0 then continue; end if;
  if b.apontamento_id is not null and exists(select 1 from private.record_edits re where re.entry_id=b.apontamento_id) then
   perform private.sync_edited_record(b.apontamento_id);
   continue;
  end if;
  entry_id:=coalesce(b.apontamento_id,gen_random_uuid());
  update public.project_activity_buckets set apontamento_id=entry_id where id=b.id;
  insert into private.activity_bucket_sync_context(transaction_id,profile_id,bucket_id,apontamento_id)
   values(txid_current(),p_profile,b.id,entry_id);
  if b.apontamento_id is null then
   if b.cliente_id is not null then
    if not exists(select 1 from public.projetos where id=b.projeto_id and created_by=p_profile) then
     raise exception 'Projeto sem acesso'; end if;
    cid:=b.cliente_id;
   else
    select cliente_id into cid from public.projetos where id=b.projeto_id and created_by=p_profile;
    if not found then raise exception 'Projeto sem acesso'; end if;
   end if;
   insert into public.apontamentos(id,profile_id,cliente_id,projeto_id,data,descricao,horas_gastas,
    modo,status,approval_status,tipo,capture_bucket_id)
   values(entry_id,p_profile,cid,b.projeto_id,b.day,b.review_label,b.accounted_seconds/3600,
    'manual','finalizado','aprovado','projeto',b.id);
  else
   if not exists(select 1 from public.apontamentos where id=entry_id and profile_id=p_profile
    and capture_bucket_id=b.id and projeto_id=b.projeto_id and data=b.day and modo='manual'
    and status='finalizado' and approval_status='aprovado') then raise exception 'Identidade do apontamento diverge do bucket'; end if;
   if exists(select 1 from public.apontamentos where id=entry_id
    and abs(horas_gastas-b.accounted_seconds/3600)<0.00000001 and descricao=b.review_label) then
    delete from private.activity_bucket_sync_context where transaction_id=txid_current() and bucket_id=b.id;
    continue;
   end if;
   update public.apontamentos set horas_gastas=b.accounted_seconds/3600,descricao=b.review_label
   where id=entry_id and profile_id=p_profile and capture_bucket_id=b.id;
   if not found then raise exception 'Apontamento oficial do bucket não encontrado'; end if;
  end if;
  delete from private.activity_bucket_sync_context where transaction_id=txid_current() and bucket_id=b.id;
 end loop;
end $function$
;

CREATE OR REPLACE FUNCTION private.reconcile_activity_segments_for(p_profile uuid, p_device uuid, p_days date[])
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
 timers tstzmultirange; b public.project_activity_buckets; entry_id uuid; cid uuid;
begin
 if (select role from public.profiles where id=p_profile and active) is null then raise exception 'Acesso inativo'; end if;
 perform pg_advisory_xact_lock(hashtextextended(p_profile::text,0));
 if coalesce(cardinality(p_days),0)=0 then return; end if;
 select coalesce(range_agg(tstzrange(a.hora_inicio,
   case when a.status='em_andamento' then null else a.hora_fim end,'[)')),'{}'::tstzmultirange)
 into timers from public.apontamentos a
 where a.profile_id=p_profile and a.modo='ponto' and a.capture_bucket_id is null
  and a.hora_inicio is not null
  and (a.status='em_andamento' or (a.status='finalizado' and a.hora_fim is not null))
  and exists(select 1 from unnest(p_days) d where tstzrange(a.hora_inicio,
   case when a.status='em_andamento' then null else a.hora_fim end,'[)') &&
   tstzrange(d::timestamp at time zone 'America/Sao_Paulo',(d+1)::timestamp at time zone 'America/Sao_Paulo','[)'));
 update public.activity_capture_segments s set
  accounted_intervals=s.raw_active_intervals-timers,
  accounted_seconds=coalesce((select sum(extract(epoch from(upper(r)-lower(r))))
   from unnest(s.raw_active_intervals-timers) r),0)
 where s.profile_id=p_profile and s.device_id=p_device
  and exists(select 1 from unnest(p_days) d where s.raw_interval &&
   tstzrange(d::timestamp at time zone 'America/Sao_Paulo',(d+1)::timestamp at time zone 'America/Sao_Paulo','[)'));

 update public.project_activity_buckets set accounted_seconds=0,updated_at=now()
 where profile_id=p_profile and device_id=p_device and day=any(p_days);
 with slices as (
  select s.*,d as day,tstzrange(d::timestamp at time zone 'America/Sao_Paulo',
    (d+1)::timestamp at time zone 'America/Sao_Paulo','[)') as day_range
  from public.activity_capture_segments s cross join unnest(p_days) d
  where s.profile_id=p_profile and s.device_id=p_device and s.raw_interval &&
    tstzrange(d::timestamp at time zone 'America/Sao_Paulo',(d+1)::timestamp at time zone 'America/Sao_Paulo','[)')
 ), totals as (
  select coalesce(review_projeto_id,projeto_id) as projeto_id,day,context_key,
   (array_agg(coalesce(review_title,context_label) order by evidence_captured_at desc,segment_id))[1] as label,
   sum(coalesce((select sum(extract(epoch from(upper(r)-lower(r))))
    from unnest(accounted_intervals*tstzmultirange(day_range)) r),0)) as seconds
  from slices group by coalesce(review_projeto_id,projeto_id),day,context_key
 )
 insert into public.project_activity_buckets(profile_id,device_id,day,projeto_id,context_key,review_label,accounted_seconds)
 select p_profile,p_device,day,projeto_id,context_key,label,seconds from totals
 -- cliente_id remains NULL here, matching the existing V2 bucket model; the
 -- unique index uses NULLS NOT DISTINCT and therefore safely upserts this slot.
 on conflict(profile_id,device_id,day,projeto_id,cliente_id,context_key) do update set
  review_label=excluded.review_label,accounted_seconds=excluded.accounted_seconds,updated_at=now();

 for b in select * from public.project_activity_buckets
  where profile_id=p_profile and device_id=p_device and day=any(p_days) and (projeto_id is not null or apontamento_id is not null) order by id
 loop
  if b.apontamento_id is null and b.accounted_seconds=0 then continue; end if;
  if b.apontamento_id is not null and exists(select 1 from private.record_edits re where re.entry_id=b.apontamento_id) then
   perform private.sync_edited_record(b.apontamento_id);
   continue;
  end if;
  entry_id:=coalesce(b.apontamento_id,gen_random_uuid());
  update public.project_activity_buckets set apontamento_id=entry_id where id=b.id;
  insert into private.activity_bucket_sync_context(transaction_id,profile_id,bucket_id,apontamento_id)
   values(txid_current(),p_profile,b.id,entry_id);
  if b.apontamento_id is null then
   select cliente_id into cid from public.projetos where id=b.projeto_id and created_by=p_profile;
   if not found then raise exception 'Projeto sem acesso'; end if;
   insert into public.apontamentos(id,profile_id,cliente_id,projeto_id,data,descricao,horas_gastas,
    modo,status,approval_status,tipo,capture_bucket_id)
   values(entry_id,p_profile,cid,b.projeto_id,b.day,b.review_label,b.accounted_seconds/3600,
    'manual','finalizado','aprovado','projeto',b.id);
  else
   if not exists(select 1 from public.apontamentos where id=entry_id and profile_id=p_profile
    and capture_bucket_id=b.id and projeto_id=b.projeto_id and data=b.day and modo='manual'
    and status='finalizado' and approval_status='aprovado') then raise exception 'Identidade do apontamento diverge do bucket'; end if;
   if exists(select 1 from public.apontamentos where id=entry_id
    and abs(horas_gastas-b.accounted_seconds/3600)<0.00000001 and descricao=b.review_label) then
    delete from private.activity_bucket_sync_context where transaction_id=txid_current() and bucket_id=b.id;
    continue;
   end if;
   update public.apontamentos set horas_gastas=b.accounted_seconds/3600,descricao=b.review_label
   where id=entry_id and profile_id=p_profile and capture_bucket_id=b.id;
   if not found then raise exception 'Apontamento oficial do bucket não encontrado'; end if;
  end if;
  delete from private.activity_bucket_sync_context where transaction_id=txid_current() and bucket_id=b.id;
 end loop;
end $function$
;

CREATE OR REPLACE FUNCTION private.confirm_daily_activity(p_day date, p_context_key text, p_title text, p_projeto_id uuid DEFAULT NULL::uuid, p_cliente_id uuid DEFAULT NULL::uuid, p_empresa_id uuid DEFAULT NULL::uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  uid uuid:=auth.uid(); activity public.activity_daily; clean_title text:=nullif(btrim(p_title),'');
  dest private.activity_destination; entry_id uuid; existing_entry public.apontamentos;
  rule public.activity_context_rules; effective_projeto_id uuid:=p_projeto_id;
begin
  if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
  if p_day is null or p_context_key is null or clean_title is null or length(clean_title)>160 then
    raise exception 'Título inválido';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
  if exists(select 1 from public.project_activity_buckets where profile_id=uid and day=p_day) then
    raise exception 'Dia já usa captura V2; não confirme novamente pela V1';
  end if;
  if exists(select 1 from public.activity_allocations
            where profile_id=uid and day=p_day and context_key=p_context_key) then
    raise exception 'Este contexto já foi dividido em alocações; edite pelas alocações';
  end if;
  select * into activity from public.activity_daily
    where profile_id=uid and day=p_day and context_key=p_context_key for update;
  if not found then raise exception 'Registro diário não encontrado'; end if;
  if activity.detected_seconds<=activity.confirmed_seconds then raise exception 'Não há tempo novo para confirmar'; end if;
  if activity.apontamento_id is not null then
    select * into existing_entry from public.apontamentos
      where id=activity.apontamento_id and profile_id=uid and approval_status='aprovado' for update;
    if not found then raise exception 'Apontamento oficial não encontrado'; end if;
    -- A null p_projeto_id on a growth reconfirm means "no destino change
    -- requested", not "clear the destino" — symmetric with how p_cliente_id
    -- and p_empresa_id are already treated below. Without this guard, a
    -- context first confirmed through an auto-applied rule (projeto filled
    -- in without the caller ever passing it) could never be reconfirmed by a
    -- caller that, as usual, passes no destino again.
    if (p_projeto_id is not null and p_projeto_id is distinct from activity.projeto_id)
      or (p_cliente_id is not null and p_cliente_id is distinct from existing_entry.cliente_id)
      or (p_empresa_id is not null and p_empresa_id is distinct from existing_entry.empresa_id)
      or (p_projeto_id is not null)::int+(p_cliente_id is not null)::int+(p_empresa_id is not null)::int>1 then
      raise exception 'Destino já definido para este apontamento';
    end if;
    update public.activity_daily set confirmed_seconds=detected_seconds,review_label=clean_title,updated_at=now()
      where profile_id=uid and day=p_day and context_key=p_context_key;
    if exists(select 1 from private.record_edits re where re.entry_id=activity.apontamento_id) then
      perform private.sync_edited_record(activity.apontamento_id);
      return activity.apontamento_id;
    end if;
    update public.apontamentos set horas_gastas=activity.detected_seconds/3600,descricao=clean_title
      where id=activity.apontamento_id and profile_id=uid and data=p_day and approval_status='aprovado';
    if not found then raise exception 'Apontamento oficial não encontrado'; end if;
    return activity.apontamento_id;
  end if;
  if p_projeto_id is null and p_cliente_id is null and p_empresa_id is null then
    select * into rule from public.activity_context_rules
      where profile_id=uid and context_key=p_context_key and ativo limit 1;
    if found then
      begin
        -- A stored rule carries all three columns for a project-based rule
        -- (projeto_id plus the client/company it had at save time), but
        -- resolve_activity_destination requires exactly one anchor and
        -- re-derives the rest itself. Reconstruct the single original anchor
        -- instead of replaying every stored column.
        dest:=private.resolve_activity_destination(
          rule.projeto_id,
          case when rule.projeto_id is null then rule.cliente_id end,
          case when rule.projeto_id is null and rule.cliente_id is null then rule.empresa_id end);
        effective_projeto_id:=rule.projeto_id;
        update public.activity_context_rules set last_used_at=now()
          where profile_id=uid and context_key=p_context_key;
      exception when raise_exception then
        update public.activity_context_rules set ativo=false
          where profile_id=uid and context_key=p_context_key;
        dest:=private.resolve_activity_destination(null,null,null);
        effective_projeto_id:=null;
      end;
    else
      dest:=private.resolve_activity_destination(null,null,null);
    end if;
  else
    dest:=private.resolve_activity_destination(p_projeto_id,p_cliente_id,p_empresa_id);
  end if;
  insert into public.apontamentos(profile_id,cliente_id,projeto_id,empresa_id,data,descricao,horas_gastas,modo,status,approval_status,tipo)
  values(uid,dest.cliente_id,effective_projeto_id,dest.empresa_id,p_day,clean_title,activity.detected_seconds/3600,'manual','finalizado','aprovado',dest.tipo)
  returning id into entry_id;
  update public.activity_daily set confirmed_seconds=detected_seconds,review_label=clean_title,
    apontamento_id=entry_id,projeto_id=effective_projeto_id,updated_at=now()
  where profile_id=uid and day=p_day and context_key=p_context_key;
  return entry_id;
end $function$
;

CREATE OR REPLACE FUNCTION private.discount_legacy_timer_capture(p_entry_id uuid, p_inicio timestamp with time zone, p_fim timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
 uid uuid:=auth.uid(); daily public.activity_daily; suggestion public.activity_suggestions;
 entry public.apontamentos; previous tstzmultirange; uncovered tstzmultirange;
 key_ text; seconds_ numeric; discount_ numeric; remaining numeric; source_remaining numeric; allocation public.activity_allocations; allocation_total numeric; allocation_budget numeric; allocation_left numeric; allocation_discount numeric;
 debits jsonb:='{}'::jsonb; evidence jsonb:='[]'::jsonb; ids jsonb:='[]'::jsonb; item record;
begin
 if not private.can_adjust_timer_entry(p_entry_id) or not exists(select 1 from public.apontamentos
  where id=p_entry_id and profile_id=uid and modo='ponto' and status='finalizado')
 then raise exception 'Ajuste de captura exige contexto privado de cronômetro'; end if;
 -- Caller owns the actor lock before any source/entry row lock.
 for daily in select * from public.activity_daily where profile_id=uid and detected_seconds>0
  and tstzrange(first_seen_at,last_seen_at+interval '1 minute','[)') && tstzrange(p_inicio,p_fim,'[)')
  order by day,context_key for update
 loop
  key_:=daily.day::text||'/'||daily.context_key;
  select covered into previous from private.legacy_timer_overlap_debits
   where profile_id=uid and source_kind='daily' and source_key=key_;
  uncovered:=tstzmultirange(tstzrange(daily.first_seen_at,daily.last_seen_at+interval '1 minute','[)')
    *tstzrange(p_inicio,p_fim,'[)'))-coalesce(previous,'{}'::tstzmultirange);
  if uncovered='{}'::tstzmultirange then continue; end if;
  -- Quantize cumulative coverage, not each adjustment, retaining fractional carry.
  select round(coalesce(sum(extract(epoch from(upper(r)-lower(r)))),0),3)
   into seconds_ from unnest(coalesce(previous,'{}'::tstzmultirange)+uncovered) r;
  seconds_:=seconds_-round(coalesce((select sum(extract(epoch from(upper(r)-lower(r))))
   from unnest(coalesce(previous,'{}'::tstzmultirange)) r),0),3);
  discount_:=least(daily.confirmed_seconds,seconds_);
  -- Product decision: an aggregate split has no destination interval evidence.
  -- Debit every allocation proportionally, at its stored millisecond precision.
  select coalesce(sum(seconds),0) into allocation_total from public.activity_allocations
   where profile_id=uid and day=daily.day and context_key=daily.context_key;
  if discount_>0 and allocation_total>0 then
   if allocation_total<>daily.confirmed_seconds or daily.apontamento_id is not null
   then raise exception 'Alocações e confirmação diária inconsistentes; ajuste cancelado'; end if;
   allocation_budget:=discount_; allocation_left:=allocation_total;
   for allocation in select * from public.activity_allocations
    where profile_id=uid and day=daily.day and context_key=daily.context_key order by id for update
   loop
    allocation_discount:=least(allocation.seconds,allocation_budget,
     greatest(round(allocation_budget*allocation.seconds/allocation_left,3),
      allocation_budget-(allocation_left-allocation.seconds),0));
    allocation_left:=allocation_left-allocation.seconds;
    allocation_budget:=allocation_budget-allocation_discount;
    if allocation_discount<=0 then continue; end if;
    insert into private.project_timer_write_context(transaction_id,profile_id,entry_id)
     values(txid_current(),uid,allocation.apontamento_id) on conflict do nothing;
    debits:=jsonb_set(debits,array[allocation.apontamento_id::text],to_jsonb(allocation_discount));
    if allocation_discount>=allocation.seconds then
     delete from public.activity_allocations where id=allocation.id;
    else
     update public.activity_allocations set seconds=seconds-allocation_discount where id=allocation.id;
    end if;
    evidence:=evidence||jsonb_build_array(jsonb_build_object('source','allocation','key',allocation.id,
     'discount_seconds',allocation_discount,'policy','proportional'));
   end loop;
   if allocation_budget<>0 then raise exception 'Rateio não conservou os segundos descontados'; end if;
  end if;
  if daily.apontamento_id is not null and discount_>0 then
   insert into private.project_timer_write_context(transaction_id,profile_id,entry_id)
    values(txid_current(),uid,daily.apontamento_id) on conflict do nothing;
   debits:=jsonb_set(debits,array[daily.apontamento_id::text],
    to_jsonb(greatest(coalesce((debits->>daily.apontamento_id::text)::numeric,0),discount_)));
  end if;
  insert into private.legacy_timer_overlap_debits(profile_id,source_kind,source_key,canonical_key,covered,debited_seconds,last_transaction)
   values(uid,'daily',key_,key_,coalesce(previous,'{}'::tstzmultirange)+uncovered,discount_,txid_current())
   on conflict(profile_id,source_kind,source_key) do update
    set covered=excluded.covered,debited_seconds=legacy_timer_overlap_debits.debited_seconds+excluded.debited_seconds,
        last_transaction=txid_current(),updated_at=now();
  update public.activity_daily set confirmed_seconds=confirmed_seconds-discount_,
   -- Suppress the same window from pending time too, so immediate confirmation
   -- cannot recreate the duplicate. V1 offline ingestion already filters timers.
   detected_seconds=greatest(confirmed_seconds-discount_,detected_seconds-least(detected_seconds,round(seconds_,3))),
   apontamento_id=case when confirmed_seconds-discount_<=0 then null else apontamento_id end,
   projeto_id=case when confirmed_seconds-discount_<=0 then null else projeto_id end,updated_at=now()
  where profile_id=uid and day=daily.day and context_key=daily.context_key;
  evidence:=evidence||jsonb_build_array(jsonb_build_object('source','daily','key',key_,'discount_seconds',discount_));
 end loop;
 for suggestion in select * from public.activity_suggestions where profile_id=uid
  and tstzrange(minute_start,minute_start+interval '1 minute','[)') && tstzrange(p_inicio,p_fim,'[)')
  order by minute_start,context_key for update
 loop
  key_:=extract(epoch from suggestion.minute_start)::text||'/'||suggestion.context_key;
  select covered into previous from private.legacy_timer_overlap_debits
   where profile_id=uid and source_kind='suggestion' and source_key=key_;
  uncovered:=tstzmultirange(tstzrange(suggestion.minute_start,suggestion.minute_start+interval '1 minute','[)')
    *tstzrange(p_inicio,p_fim,'[)'))-coalesce(previous,'{}'::tstzmultirange);
  select coalesce(sum(extract(epoch from(upper(r)-lower(r)))),0) into seconds_ from unnest(uncovered) r;
  discount_:=least(suggestion.active_seconds,seconds_);
  if discount_<=0 then continue; end if;
  if suggestion.state='confirmado' then
   insert into private.project_timer_write_context(transaction_id,profile_id,entry_id)
    values(txid_current(),uid,suggestion.apontamento_id) on conflict do nothing;
   -- If two legacy source tables reference one entry, charge it only once.
   debits:=jsonb_set(debits,array[suggestion.apontamento_id::text],
    to_jsonb(greatest(coalesce((debits->>suggestion.apontamento_id::text)::numeric,0),discount_)));
  end if;
  insert into private.legacy_timer_overlap_debits(profile_id,source_kind,source_key,canonical_key,covered,debited_seconds,last_transaction)
   values(uid,'suggestion',key_,extract(epoch from suggestion.minute_start)::text||'/'||private.timer_capture_context_key(suggestion.context_key,suggestion.context_label),coalesce(previous,'{}'::tstzmultirange)+uncovered,discount_,txid_current())
   on conflict(profile_id,source_kind,source_key) do update
    set covered=excluded.covered,debited_seconds=legacy_timer_overlap_debits.debited_seconds+excluded.debited_seconds,
        last_transaction=txid_current(),updated_at=now();
  if discount_>=suggestion.active_seconds then
   delete from public.activity_suggestions where profile_id=uid and minute_start=suggestion.minute_start and context_key=suggestion.context_key;
  else
   update public.activity_suggestions set active_seconds=active_seconds-discount_
    where profile_id=uid and minute_start=suggestion.minute_start and context_key=suggestion.context_key;
  end if;
  evidence:=evidence||jsonb_build_array(jsonb_build_object('source','suggestion','key',key_,'discount_seconds',discount_));
 end loop;
 for item in select key,value from jsonb_each_text(debits) order by key
 loop
  select * into entry from public.apontamentos where id=item.key::uuid and profile_id=uid for update;
  if not found or entry.timer_session_id is not null or entry.capture_bucket_id is not null
   or entry.modo<>'manual' or entry.status<>'finalizado' or entry.horas_gastas is null
  then raise exception 'Fonte de coleta antiga inconsistente; ajuste cancelado'; end if;
  remaining:=round(greatest(0,entry.horas_gastas-item.value::numeric/3600),8);
  -- Reuse the source's stored remainder to avoid cumulative 8-decimal hour
  -- rounding leaving a zero source linked to a microscopic official entry.
  select greatest(
   coalesce((select max(confirmed_seconds) from public.activity_daily where apontamento_id=entry.id),0),
   coalesce((select max(active_seconds) from public.activity_suggestions where apontamento_id=entry.id),0),
   coalesce((select max(seconds) from public.activity_allocations where apontamento_id=entry.id),0))
   into source_remaining;
  if abs(remaining-source_remaining/3600)<=0.00000002 then
   remaining:=round(source_remaining/3600,8); end if;
  if remaining<=0 then
   -- Do not remove an official entry still backing uncovered confirmed evidence.
   if exists(select 1 from public.activity_daily where apontamento_id=entry.id and confirmed_seconds>0)
    or exists(select 1 from public.activity_suggestions where apontamento_id=entry.id and state='confirmado')
    or exists(select 1 from public.activity_allocations where apontamento_id=entry.id)
   then raise exception 'Apontamento compartilhado ainda contém captura fora da sobreposição'; end if;
   delete from public.apontamentos where id=entry.id and profile_id=uid;
  else
   update public.apontamentos set horas_gastas=remaining where id=entry.id and profile_id=uid;
  end if;
  ids:=ids||jsonb_build_array(entry.id);
 end loop;
 return jsonb_build_object('entry_ids',ids,'sources',evidence,'daily_window_approximation',true);
end $function$
;
CREATE OR REPLACE FUNCTION public.ajustar_horario_cronometro(p_entry_id uuid, p_inicio timestamp with time zone, p_fim timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare e public.apontamentos; s public.project_timer_sessions; n integer; segundos numeric; legacy_debits jsonb;
begin
 if auth.uid() is null or private.current_role() is null then
  raise exception 'Usuário sem acesso ativo'; end if;
 if p_inicio is null or p_fim is null or not isfinite(p_inicio) or not isfinite(p_fim) then
  raise exception 'Informe início e fim'; end if;
 if p_fim <= p_inicio then raise exception 'O fim precisa ser depois do início'; end if;

 -- Captura e Parar cronômetro usam este bloqueio antes de qualquer linha.
 -- SELECT FOR UPDATE primeiro inverteria a ordem e poderia travar a captura.
 perform pg_advisory_xact_lock(hashtextextended(auth.uid()::text,0));

 select * into e from public.apontamentos
  where id=p_entry_id and profile_id=auth.uid() for update;
 if not found then raise exception 'Registro não encontrado'; end if;
 if e.timer_session_id is null then raise exception 'Este registro não é de cronômetro'; end if;
 if e.status<>'finalizado' then raise exception 'Pare o cronômetro antes de ajustar o horário'; end if;

 if e.record_revision>0 then
  perform private.editar_registro_completo(e.id,jsonb_build_object(
   'descricao',e.descricao,'detalhe',e.detalhe,'data',(p_inicio at time zone 'America/Sao_Paulo')::date,
   'seconds',extract(epoch from(p_fim-p_inicio)),'hora_inicio',p_inicio,'hora_fim',p_fim,
   'projeto_id',e.projeto_id,'cliente_id',e.cliente_id,'empresa_id',e.empresa_id),e.record_revision);
  return jsonb_build_object('entry_id',e.id,'timer_session_id',e.timer_session_id,
   'started_at',p_inicio,'stopped_at',p_fim,'total_seconds',extract(epoch from(p_fim-p_inicio)));
 end if;
 -- Nem uma sessão originalmente única pode virar vários dias neste caminho.
 -- O limite final é exclusivo, portanto terminar exatamente à meia-noite é válido.
 if (p_inicio at time zone 'America/Sao_Paulo')::date
   <>((p_fim-interval '1 microsecond') at time zone 'America/Sao_Paulo')::date then
  raise exception 'Intervalo atravessa a virada do dia; ajuste indisponível'; end if;

 -- Sessão dividida na virada do dia tem mais de um apontamento; redistribuir
 -- por dia é outro problema e não entra por engano neste caminho.
 select count(*) into n from public.apontamentos where timer_session_id=e.timer_session_id;
 if n<>1 then raise exception 'Sessão dividida entre dias; ajuste indisponível'; end if;

 select * into s from public.project_timer_sessions
  where id=e.timer_session_id and profile_id=auth.uid() for update;
 if not found then raise exception 'Sessão do cronômetro não encontrada'; end if;

 segundos:=extract(epoch from(p_fim-p_inicio));

 -- O contexto de escrita é o que o guard reconhece como alteração autorizada.
 insert into private.project_timer_write_context(transaction_id,profile_id,entry_id)
  values(txid_current(),auth.uid(),e.id);

 legacy_debits:=private.discount_legacy_timer_capture(e.id,p_inicio,p_fim);

 update public.project_timer_sessions
  set started_at=p_inicio, stopped_at=p_fim, total_seconds=segundos,
      result=coalesce(result,'{}'::jsonb)||jsonb_build_object(
       'adjusted_at',now(),'started_at',p_inicio,'stopped_at',p_fim,
       'total_seconds',segundos,'legacy_capture_adjustments',
       coalesce(s.result->'legacy_capture_adjustments','[]'::jsonb)||jsonb_build_array(
        legacy_debits||jsonb_build_object('adjusted_at',now(),'started_at',p_inicio,'stopped_at',p_fim)))
  where id=s.id;

 update public.apontamentos
  set hora_inicio=p_inicio, hora_fim=p_fim, horas_gastas=segundos/3600.0,
      data=(p_inicio at time zone 'America/Sao_Paulo')::date
  where id=e.id;

 delete from private.project_timer_write_context
  where transaction_id=txid_current() and profile_id=auth.uid()
   and (entry_id=e.id or entry_id in(select value::uuid from jsonb_array_elements_text(legacy_debits->'entry_ids')));

 return jsonb_build_object('entry_id',e.id,'timer_session_id',s.id,
                           'started_at',p_inicio,'stopped_at',p_fim,
                           'total_seconds',segundos,'legacy_capture_adjustments',legacy_debits);
end $function$
;
CREATE OR REPLACE FUNCTION public.checar_empresa_apontamento()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
begin
 if private.can_write_record(new.id,new.profile_id) then return new;end if;
 if private.is_device_bucket_sync(to_jsonb(new),case when tg_op='UPDATE' then to_jsonb(old) else null end)
 then return new; end if;
 if new.empresa_id is not null and not private.can_read_empresa(new.empresa_id)
 then raise exception 'Empresa sem acesso'; end if;
 return new;
end $function$
;
CREATE OR REPLACE FUNCTION private.stop_project_timer(p_entry_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
 uid uuid:=auth.uid(); e public.apontamentos; s public.project_timer_sessions;
 ending timestamptz; part_start timestamptz; part_end timestamptz; boundary timestamptz;
 day_ date; ids uuid[]:='{}'; v_entry_id uuid; receipt jsonb;
begin
 if uid is null or private.current_role() is null then raise exception 'Usuário sem acesso ativo'; end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
 select * into e from public.apontamentos where id=p_entry_id and profile_id=uid for update;
 if not found or (e.projeto_id is null and e.timer_session_id is null) or e.modo<>'ponto' then raise exception 'Cronômetro de projeto inexistente ou sem acesso'; end if;
 if e.timer_session_id is not null then
  select * into s from public.project_timer_sessions where id=e.timer_session_id and profile_id=uid for update;
  if not found then raise exception 'Sessão de cronômetro inconsistente'; end if;
  if s.result is not null then return s.result; end if;
 else
  if e.status<>'em_andamento' then raise exception 'Cronômetro não está em andamento'; end if;
  insert into public.project_timer_sessions(profile_id,projeto_id,original_entry_id,started_at)
   values(uid,e.projeto_id,e.id,e.hora_inicio) returning * into s;
 end if;
 if e.id<>s.original_entry_id or e.status<>'em_andamento' or e.approval_status not in ('rascunho','rejeitado')
  then raise exception 'Cronômetro não está disponível para finalizar'; end if;
 ending:=clock_timestamp();
 if not isfinite(e.hora_inicio) or ending<=e.hora_inicio then raise exception 'Intervalo do cronômetro inválido'; end if;
 part_start:=e.hora_inicio;
 while part_start<ending loop
  day_:=(part_start at time zone 'America/Sao_Paulo')::date;
  boundary:=(day_+1)::timestamp at time zone 'America/Sao_Paulo';
  part_end:=least(ending,boundary);
  v_entry_id:=case when cardinality(ids)=0 then e.id else gen_random_uuid() end;
  insert into private.project_timer_write_context values(txid_current(),uid,v_entry_id);
  if v_entry_id=e.id then
   update public.apontamentos set timer_session_id=s.id,data=day_,hora_inicio=part_start,
    hora_fim=part_end,status='finalizado' where id=e.id;
  else
   insert into public.apontamentos(id,profile_id,projeto_id,cliente_id,empresa_id,descricao,data,
    tipo,modo,status,approval_status,hora_inicio,hora_fim,timer_session_id)
   values(v_entry_id,uid,e.projeto_id,e.cliente_id,e.empresa_id,e.descricao,day_,e.tipo,
    'ponto','finalizado',e.approval_status,part_start,part_end,s.id);
  end if;
  delete from private.project_timer_write_context c where c.transaction_id=txid_current() and c.entry_id=v_entry_id;
  ids:=array_append(ids,v_entry_id); part_start:=part_end;
 end loop;
 receipt:=jsonb_build_object('timer_session_id',s.id,'entry_ids',to_jsonb(ids),
  'started_at',s.started_at,'stopped_at',ending,'total_seconds',extract(epoch from(ending-s.started_at)));
 update public.project_timer_sessions set stopped_at=ending,total_seconds=extract(epoch from(ending-started_at)),result=receipt where id=s.id;
 return receipt;
end $function$
;

create table private.record_registration_requests(
 profile_id uuid not null references public.profiles(id),request_id uuid not null,
 source jsonb not null,fields jsonb not null,entry_id uuid not null references public.apontamentos(id),
 primary key(profile_id,request_id)
);
revoke all on private.record_registration_requests from public,anon,authenticated;
create function private.registrar_coleta_editada(p_request_id uuid,p_source jsonb,p_fields jsonb)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare uid uuid:=auth.uid(); prior private.record_registration_requests; bucket public.project_activity_buckets;
 daily public.activity_daily; eid uuid; receipt jsonb; result jsonb;
begin
 if uid is null or private.current_role() is null then raise exception 'Acesso inativo';end if;
 if p_request_id is null or jsonb_typeof(p_source)<>'object' or jsonb_typeof(p_fields)<>'object'
 then raise exception 'Dados de registro inválidos';end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
 select * into prior from private.record_registration_requests where profile_id=uid and request_id=p_request_id;
 if found then
  if prior.source is distinct from p_source or prior.fields is distinct from p_fields
  then raise exception 'Solicitação já utilizada com outros dados';end if;
  return (select to_jsonb(a) from public.apontamentos a where id=prior.entry_id and profile_id=uid);
 end if;
 if p_source->>'kind'='daily' then
  select * into daily from public.activity_daily where profile_id=uid and day=(p_source->>'day')::date
   and context_key=p_source->>'context_key' for update;
  if not found or daily.detected_seconds<=daily.confirmed_seconds then raise exception 'Não há tempo pendente para registrar';end if;
  receipt:=private.split_pending_daily_activity(daily.day,(p_fields->>'data')::date,daily.context_key,p_request_id,
   left(p_fields->>'descricao',160),p_fields->>'detalhe',daily.detected_seconds-daily.confirmed_seconds,
   null,null,null,null,null);
  eid:=(receipt->>'child_entry_id')::uuid;
 elsif p_source->>'kind'='bucket' then
  select * into bucket from public.project_activity_buckets where id=(p_source->>'id')::uuid and profile_id=uid for update;
  if not found or bucket.apontamento_id is not null or bucket.accounted_seconds<=0
  then raise exception 'Atividade já registrada ou sem tempo pendente';end if;
  eid:=gen_random_uuid();
  insert into private.record_edit_write_context values(txid_current(),eid,uid);
  update public.project_activity_buckets set apontamento_id=eid,registered_at=now() where id=bucket.id;
  insert into public.apontamentos(id,profile_id,data,descricao,horas_gastas,modo,status,approval_status,tipo,capture_bucket_id)
  values(eid,uid,bucket.day,bucket.review_label,bucket.accounted_seconds/3600,'manual','finalizado','aprovado','interno',bucket.id);
  delete from private.record_edit_write_context where transaction_id=txid_current() and entry_id=eid;
 else raise exception 'Fonte de coleta inválida';end if;
 result:=private.editar_registro_completo(eid,p_fields,0);
 insert into private.record_registration_requests values(uid,p_request_id,p_source,p_fields,eid);
 return result;
end $f$;
revoke all on function private.registrar_coleta_editada(uuid,jsonb,jsonb) from public,anon;
grant execute on function private.registrar_coleta_editada(uuid,jsonb,jsonb) to authenticated;
create function public.registrar_coleta_editada(p_request_id uuid,p_source jsonb,p_fields jsonb)
returns jsonb language sql security invoker set search_path='' as $f$
 select private.registrar_coleta_editada(p_request_id,p_source,p_fields)
$f$;
revoke all on function public.registrar_coleta_editada(uuid,jsonb,jsonb) from public,anon;
grant execute on function public.registrar_coleta_editada(uuid,jsonb,jsonb) to authenticated;
comment on column public.apontamentos.record_revision is 'Official record revision; source capture and measured timer receipt remain preserved.';
comment on table private.record_edits is 'Original official snapshot and additive duration correction. Source growth is added without overwriting edited metadata.';
savepoint edit_tests;
do $test$
declare
 uid uuid:=gen_random_uuid(); other_uid uuid:=gen_random_uuid(); eid uuid:=gen_random_uuid(); payload jsonb; result jsonb; blocked boolean;
begin
 insert into auth.users(id,raw_user_meta_data) values(uid,'{"nome":"Edição rollback"}'),(other_uid,'{"nome":"Outro rollback"}');
 update public.profiles set active=true where id in(uid,other_uid);
 perform set_config('request.jwt.claim.sub',uid::text,true);
 insert into public.apontamentos(id,profile_id,data,descricao,horas_gastas,modo,status,approval_status,tipo)
 values(eid,uid,current_date,'Original',1,'manual','finalizado','aprovado','interno');
 payload:=jsonb_build_object('descricao','Editada','detalhe','Descrição completa','data',current_date-1,
 'seconds',7200,'hora_inicio',null,'hora_fim',null,'projeto_id',null,'cliente_id',null,'empresa_id',null);
 set local role authenticated;
 result:=public.editar_registro_completo(eid,payload,0);
 if not exists(select 1 from public.apontamentos where id=eid and descricao='Editada' and detalhe='Descrição completa'
  and data=current_date-1 and horas_gastas=2 and approval_status='aprovado' and record_revision=1)
 then raise exception 'FAIL complete approved edit';end if;
 blocked:=false;
 begin perform public.editar_registro_completo(eid,payload,0);exception when serialization_failure then blocked:=true;end;
 if not blocked then raise exception 'FAIL stale edit overwrote record';end if;
 blocked:=false;
 begin update public.apontamentos set horas_gastas=3 where id=eid;exception when raise_exception then blocked:=true;end;
 if not blocked then raise exception 'FAIL direct approved update allowed';end if;
 blocked:=false;
 begin perform public.editar_registro_completo(eid,payload||'{"seconds":-1}',1);exception when raise_exception then blocked:=true;end;
 if not blocked or (select horas_gastas from public.apontamentos where id=eid)<>2 then raise exception 'FAIL invalid edit/atomicity';end if;
 perform set_config('request.jwt.claim.sub',other_uid::text,true);
 blocked:=false;
 begin perform public.editar_registro_completo(eid,payload,1);exception when raise_exception then blocked:=true;end;
 if not blocked then raise exception 'FAIL other owner edit';end if;
 reset role;
end $test$;

do $test$
declare
 uid uuid:=gen_random_uuid(); device uuid:=gen_random_uuid(); project uuid:=gen_random_uuid();
 segment uuid:=gen_random_uuid(); eid uuid; bucket_id uuid; timer_id uuid; session_id uuid; sid2 uuid;
 payload jsonb; result jsonb; batch jsonb; receipt jsonb; request_id uuid:=gen_random_uuid();
 t timestamptz:=((now() at time zone 'America/Sao_Paulo')::date-1+time '09:00') at time zone 'America/Sao_Paulo';
 d date:=(now() at time zone 'America/Sao_Paulo')::date-1; before_seconds numeric; blocked boolean;
begin
 insert into auth.users(id,raw_user_meta_data) values(uid,'{"nome":"Sources edit rollback"}');
 update public.profiles set active=true where id=uid;
 perform set_config('request.jwt.claim.sub',uid::text,true);
 set local role authenticated;
 insert into public.projetos(id,nome,status) values(project,'Edit fixture','em_andamento');
 insert into public.capture_devices(profile_id,device_id) values(uid,device);
 batch:=jsonb_build_array(jsonb_build_object('segment_id',segment,'start_at',t,'end_at',t+interval '10 minutes',
 'active_seconds',600,'context_key','app:edit-fixture','context_label','Original'));
 perform public.ingest_activity_segments_v2(device,now(),batch);
 select id into bucket_id from public.project_activity_buckets where profile_id=uid and context_key='app:edit-fixture';
 payload:=jsonb_build_object('descricao','Título ajustado','detalhe','Detalhes','data',d-1,'seconds',1200,
 'hora_inicio',null,'hora_fim',null,'projeto_id',null,'cliente_id',null,'empresa_id',null);
 result:=public.registrar_coleta_editada(request_id,jsonb_build_object('kind','bucket','id',bucket_id),payload);
 eid:=(result->>'id')::uuid;
 if eid is null or abs((result->>'horas_gastas')::numeric*3600-1200)>0.0001 then raise exception 'FAIL V2 full editor registration';end if;
 if (public.registrar_coleta_editada(request_id,jsonb_build_object('kind','bucket','id',bucket_id),payload)->>'id')::uuid<>eid
 then raise exception 'FAIL registration idempotency';end if;
 batch:=jsonb_set(jsonb_set(batch,'{0,end_at}',to_jsonb(t+interval '15 minutes')),'{0,active_seconds}','900');
 perform public.ingest_activity_segments_v2(device,now()+interval '1 second',batch);
 perform public.ingest_activity_segments_v2(device,now()+interval '1 second',batch);
 if not exists(select 1 from public.apontamentos where id=eid and abs(horas_gastas*3600-1500)<0.0001
  and descricao='Título ajustado' and data=d-1 and detalhe='Detalhes')
 then raise exception 'FAIL V2 growth overwrote adjustment';end if;
 if (select count(*) from public.apontamentos where profile_id=uid)<>1 then raise exception 'FAIL V2 duplicate';end if;
 if not exists(select 1 from public.activity_capture_segments where segment_id=segment and raw_active_seconds=900
  and context_label='Original') then raise exception 'FAIL raw evidence edited';end if;
 -- Timer split across midnight. Edit only one daily entry and keep measured receipt.
 insert into public.apontamentos(profile_id,projeto_id,descricao,modo,status,hora_inicio,tipo)
 values(uid,project,'Midnight fixture','ponto','em_andamento',(d+time '23:50') at time zone 'America/Sao_Paulo','projeto')
 returning id into timer_id;
 blocked:=false;
 begin perform public.editar_registro_completo(timer_id,payload,0);exception when raise_exception then blocked:=true;end;
 if not blocked then raise exception 'FAIL running timer editable';end if;
 receipt:=public.stop_project_timer(timer_id);
 session_id:=(receipt->>'timer_session_id')::uuid;
 select id,horas_gastas into sid2,before_seconds from public.apontamentos where timer_session_id=session_id and id<>timer_id limit 1;
 payload:=payload||jsonb_build_object('descricao','Cronômetro corrigido','data',d-2,'seconds',3600,
  'hora_inicio',(d-2+time '09:00') at time zone 'America/Sao_Paulo',
  'hora_fim',(d-2+time '10:00') at time zone 'America/Sao_Paulo','projeto_id',null);
 perform public.editar_registro_completo(timer_id,payload,0);
 if not exists(select 1 from public.apontamentos where id=timer_id and horas_gastas=1 and timer_seconds=3600 and projeto_id is null)
 then raise exception 'FAIL timer edit';end if;
 if (select horas_gastas from public.apontamentos where id=sid2) is distinct from before_seconds
 then raise exception 'FAIL other timer day modified';end if;
 if not exists(select 1 from public.project_timer_sessions where id=session_id
  and total_seconds=(receipt->>'total_seconds')::numeric and project_timer_sessions.result ? 'official_adjustment')
 then raise exception 'FAIL measured/effective timer receipt';end if;
 perform public.stop_project_timer(timer_id);
 reset role;
end $test$;

do $test$
declare uid uuid:=gen_random_uuid(); eid uuid:=gen_random_uuid(); result jsonb; d date:=current_date-2; payload jsonb;
begin
 insert into auth.users(id,raw_user_meta_data) values(uid,'{"nome":"Legacy editing rollback"}');
 update public.profiles set active=true where id=uid;
 perform set_config('request.jwt.claim.sub',uid::text,true);
 insert into public.apontamentos(id,profile_id,data,descricao,horas_gastas,modo,status,approval_status,tipo)
 values(eid,uid,d,'Legacy title',600.0/3600,'manual','finalizado','aprovado','interno');
 insert into public.activity_daily(profile_id,day,context_key,context_label,review_label,app,project_hint,
 detected_seconds,confirmed_seconds,apontamento_id,first_seen_at,last_seen_at)
 values(uid,d,'app:legacy-edit','Legacy title','Legacy title','Editor','',600,600,eid,now()-interval '1 hour',now());
 payload:=jsonb_build_object('descricao','Corrigido','detalhe','Novo detalhe','data',d-1,'seconds',1200);
 set local role authenticated;
 perform public.editar_registro_completo(eid,payload,0);
 reset role;
 update public.activity_daily set detected_seconds=900 where profile_id=uid and day=d;
 set local role authenticated;
 perform public.confirm_daily_activity(d,'app:legacy-edit','Legacy title',null,null,null);
 if not exists(select 1 from public.apontamentos where id=eid and descricao='Corrigido' and data=d-1
 and abs(horas_gastas*3600-1500)<0.0001) then raise exception 'FAIL legacy correction/growth';end if;
 reset role;
 -- Sent record remains sent; no review spoofing.
 insert into public.apontamentos(profile_id,data,descricao,horas_gastas,modo,status,approval_status,tipo)
 values(uid,d,'Enviado',1,'manual','finalizado','enviado','interno') returning id into eid;
 set local role authenticated;
 perform public.editar_registro_completo(eid,payload,0);
 if (select approval_status from public.apontamentos where id=eid)<>'enviado' then raise exception 'FAIL sent status changed';end if;
 reset role;
end $test$;


rollback to savepoint edit_tests;
commit;