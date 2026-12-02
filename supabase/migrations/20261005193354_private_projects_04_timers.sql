begin;

-- Preserve the existing single-open-entry index (idx_apontamento_unico_aberto).
create table public.project_timer_sessions (
 id uuid primary key default gen_random_uuid(),
 profile_id uuid not null references public.profiles(id),
 projeto_id uuid not null references public.projetos(id),
 original_entry_id uuid not null unique,
 started_at timestamptz not null,
 stopped_at timestamptz,
 total_seconds numeric(18,6),
 result jsonb,
 constraint timer_session_interval check(isfinite(started_at) and
  (stopped_at is null or (isfinite(stopped_at) and stopped_at>started_at))),
 constraint timer_session_receipt check((stopped_at is null and result is null and total_seconds is null)
  or (stopped_at is not null and result is not null and total_seconds is not null and total_seconds=extract(epoch from(stopped_at-started_at))))
);
alter table public.project_timer_sessions enable row level security;
revoke all on public.project_timer_sessions from public,anon,authenticated;
grant select on public.project_timer_sessions to authenticated;
create policy own_timer_sessions_read on public.project_timer_sessions for select to authenticated
 using(profile_id=(select auth.uid()) and (select private.current_role()) is not null);
create index idx_timer_sessions_owner_project on public.project_timer_sessions(profile_id,projeto_id);
create index idx_timer_sessions_project on public.project_timer_sessions(projeto_id);

alter table public.apontamentos add column timer_session_id uuid references public.project_timer_sessions(id);
alter table public.apontamentos add column timer_seconds numeric(18,6);
alter table public.apontamentos add constraint timer_seconds_match_interval check(
 (timer_session_id is null and timer_seconds is null) or
 (timer_session_id is not null and ((hora_fim is null and timer_seconds is null)
  or (hora_fim is not null and timer_seconds is not null and timer_seconds=extract(epoch from(hora_fim-hora_inicio))))));
alter table public.apontamentos add constraint timer_session_is_manual_project
 check(timer_session_id is null or (modo='ponto' and projeto_id is not null and capture_bucket_id is null));
create index idx_entries_timer_session on public.apontamentos(timer_session_id) where timer_session_id is not null;
alter table public.project_timer_sessions add constraint timer_session_original_entry
 foreign key(original_entry_id) references public.apontamentos(id) deferrable initially deferred;

-- A client cannot manufacture an internal finalization capability via a GUC.
create table private.project_timer_write_context (
 transaction_id bigint not null,profile_id uuid not null,entry_id uuid not null,
 primary key(transaction_id,entry_id)
);
alter table private.project_timer_write_context enable row level security;
revoke all on private.project_timer_write_context from public,anon,authenticated;

create function private.guard_project_timer_entry() returns trigger
 language plpgsql security definer set search_path='' as $$
declare sid uuid; pr public.projetos; permitted boolean;
begin
 if tg_op='DELETE' then
  if old.timer_session_id is not null then raise exception 'Registros de sessão de cronômetro não podem ser apagados'; end if;
  return old;
 end if;
 permitted:=exists(select 1 from private.project_timer_write_context
  where transaction_id=txid_current() and profile_id=auth.uid() and entry_id=new.id);
 if tg_op='UPDATE' and old.modo='ponto' and old.projeto_id is not null
  and old.status='em_andamento' and not permitted
  and (new.status='finalizado' or new.projeto_id is distinct from old.projeto_id or new.modo<>'ponto') then
  raise exception 'Use Parar cronômetro para finalizar o cronômetro de projeto'; end if;
 if tg_op='UPDATE' and old.timer_session_id is not null and not permitted then
  if row(new.timer_session_id,new.profile_id,new.projeto_id,new.modo,new.status,new.hora_inicio,new.hora_fim,new.data,new.horas_gastas,new.timer_seconds)
    is distinct from row(old.timer_session_id,old.profile_id,old.projeto_id,old.modo,old.status,old.hora_inicio,old.hora_fim,old.data,old.horas_gastas,old.timer_seconds) then
   raise exception 'Use Parar cronômetro para finalizar; os intervalos da sessão são imutáveis';
  end if;
 end if;
 if (tg_op='INSERT' and new.timer_session_id is not null) or
   (tg_op='UPDATE' and new.timer_session_id is distinct from old.timer_session_id) then
  if not permitted then raise exception 'Sessão de cronômetro é atribuída pelo servidor'; end if;
 end if;
 if new.modo='ponto' and new.projeto_id is not null and new.status in ('em_andamento','pausado')
  and (tg_op='INSERT' or row(new.projeto_id,new.status,new.hora_inicio)
   is distinct from row(old.projeto_id,old.status,old.hora_inicio)) then
  if new.profile_id is distinct from auth.uid() or private.current_role() is null then raise exception 'Somente o titular pode iniciar o cronômetro'; end if;
  select * into pr from public.projetos where id=new.projeto_id and created_by=auth.uid() for update;
  if not found or pr.status='concluido' or pr.archived_at is not null then raise exception 'Projeto concluído, arquivado ou sem acesso'; end if;
  if new.hora_inicio is null or not isfinite(new.hora_inicio) or new.hora_inicio>clock_timestamp() then raise exception 'Início do cronômetro inválido'; end if;
  if tg_op='INSERT' and new.timer_session_id is null then
   -- Existing callers still INSERT the same entry shape; server supplies session.
   sid:=gen_random_uuid();
   insert into public.project_timer_sessions(id,profile_id,projeto_id,original_entry_id,started_at)
    values(sid,new.profile_id,new.projeto_id,new.id,new.hora_inicio);
   new.timer_session_id:=sid;
   new.data:=(new.hora_inicio at time zone 'America/Sao_Paulo')::date;
  end if;
 end if;
 -- Pausing cannot be represented as one continuous interval by the old schema.
 if new.timer_session_id is not null and new.status='pausado' then
  raise exception 'Pausa de sessão exige intervalos próprios; pare o cronômetro antes de pausar'; end if;
 new.timer_seconds:=case when new.timer_session_id is not null and new.hora_fim is not null
  then extract(epoch from(new.hora_fim-new.hora_inicio)) else null end;
 return new;
end $$;
revoke all on function private.guard_project_timer_entry() from public,anon,authenticated;
create trigger trg_timer_session_guard before insert or update or delete on public.apontamentos
 for each row execute function private.guard_project_timer_entry();

create function private.guard_project_with_running_timer() returns trigger
 language plpgsql security definer set search_path='' as $$
begin
 if (new.status='concluido' and old.status is distinct from new.status)
   or (new.archived_at is not null and old.archived_at is distinct from new.archived_at) then
  if exists(select 1 from public.apontamentos where projeto_id=old.id and modo='ponto'
    and status in ('em_andamento','pausado')) then
   raise exception 'Pare o cronômetro em andamento antes de concluir ou arquivar este projeto'; end if;
 end if;
 return new;
end $$;
revoke all on function private.guard_project_with_running_timer() from public,anon,authenticated;
create trigger trg_project_timer_actor_lock before update on public.projetos
 for each statement execute function private.lock_activity_actor();
create trigger trg_guard_project_running_timer before update on public.projetos
 for each row execute function private.guard_project_with_running_timer();

create function private.stop_project_timer(p_entry_id uuid) returns jsonb
 language plpgsql security definer set search_path='' as $$
declare
 uid uuid:=auth.uid(); e public.apontamentos; s public.project_timer_sessions;
 ending timestamptz; part_start timestamptz; part_end timestamptz; boundary timestamptz;
 day_ date; ids uuid[]:='{}'; v_entry_id uuid; receipt jsonb;
begin
 if uid is null or private.current_role() is null then raise exception 'Usuário sem acesso ativo'; end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
 select * into e from public.apontamentos where id=p_entry_id and profile_id=uid for update;
 if not found or e.projeto_id is null or e.modo<>'ponto' then raise exception 'Cronômetro de projeto inexistente ou sem acesso'; end if;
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
end $$;
revoke all on function private.stop_project_timer(uuid) from public,anon;
grant execute on function private.stop_project_timer(uuid) to authenticated;
create function public.stop_project_timer(p_entry_id uuid) returns jsonb
 language sql security invoker set search_path='' as $$ select private.stop_project_timer(p_entry_id) $$;
revoke all on function public.stop_project_timer(uuid) from public,anon;
grant execute on function public.stop_project_timer(uuid) to authenticated;

-- Same signature and return type; old non-project timers keep their old path.
create or replace function public.finalizar_apontamento(apontamento_id uuid) returns public.apontamentos
 language plpgsql security invoker set search_path='' as $$
declare resultado public.apontamentos;
begin
 if auth.uid() is null or private.current_role() is null then raise exception 'Usuário sem acesso ativo'; end if;
 perform pg_advisory_xact_lock(hashtextextended(auth.uid()::text,0));
 select * into resultado from public.apontamentos where id=apontamento_id and profile_id=auth.uid();
 if found and resultado.projeto_id is not null and resultado.modo='ponto' then
  perform public.stop_project_timer(apontamento_id);
  select * into resultado from public.apontamentos where id=apontamento_id and profile_id=auth.uid();
  return resultado;
 end if;
 update public.apontamentos set hora_fim=now(),status='finalizado'
  where id=apontamento_id and profile_id=auth.uid() and status='em_andamento' and modo='ponto'
  returning * into resultado;
 if not found then raise exception 'Apontamento não encontrado ou não disponível para finalizar'; end if;
 return resultado;
end $$;

-- V2 review is based only on accounted intervals, never on raw active seconds.
create view public.project_activity_review with(security_invoker=true) as
 select id,profile_id,device_id,day,context_key,review_label,accounted_seconds
 from public.project_activity_buckets where projeto_id is null and accounted_seconds>0;
revoke all on public.project_activity_review from public,anon,authenticated;
grant select on public.project_activity_review to authenticated;

-- V1 carries minute totals, not exact active pieces. Exclude any overlapping
-- minute conservatively; don't invent the position of its active seconds.
create function private.timer_overlaps_capture(p_start timestamptz,p_end timestamptz) returns boolean
 language sql stable security definer set search_path='' as $$
 select auth.uid() is not null and private.current_role() is not null and exists(
  select 1 from public.apontamentos a where a.profile_id=auth.uid() and a.modo='ponto'
   and a.hora_inicio is not null and (a.status='em_andamento' or (a.status='finalizado' and a.hora_fim is not null))
   and tstzrange(a.hora_inicio,case when a.status='em_andamento' then null else a.hora_fim end,'[)')
     && tstzrange(p_start,p_end,'[)'))
$$;
revoke all on function private.timer_overlaps_capture(timestamptz,timestamptz) from public,anon;
grant execute on function private.timer_overlaps_capture(timestamptz,timestamptz) to authenticated;

-- Moving the existing implementation preserves its normalization/validation.
alter function public.ingest_activity_day(uuid,date,timestamptz,jsonb) set schema private;
alter function private.ingest_activity_day(uuid,date,timestamptz,jsonb) rename to ingest_activity_day_before_timers;
revoke all on function private.ingest_activity_day_before_timers(uuid,date,timestamptz,jsonb) from public,anon,authenticated;
create function public.ingest_activity_day(p_device uuid,p_day date,p_captured_at timestamptz,p_rows jsonb)
 returns integer language plpgsql security definer set search_path='' as $$
declare n integer; filtered jsonb;
begin
 -- Validate even the discarded rows and retain the old transaction/day guards.
 n:=private.ingest_activity_day_before_timers(p_device,p_day,p_captured_at,p_rows);
 select coalesce(jsonb_agg(x),'[]'::jsonb) into filtered from jsonb_array_elements(p_rows) x
  where not private.timer_overlaps_capture((x->>'minute_start')::timestamptz,
    (x->>'minute_start')::timestamptz+interval '1 minute');
 if filtered<>p_rows then
  n:=private.ingest_activity_day_before_timers(p_device,p_day,p_captured_at,filtered);
 end if;
 return n;
end $$;
revoke all on function public.ingest_activity_day(uuid,date,timestamptz,jsonb) from public,anon;
grant execute on function public.ingest_activity_day(uuid,date,timestamptz,jsonb) to authenticated;

-- Remove pending V1 aggregates that cannot be located exactly. Confirmed V1
-- overlap must be corrected explicitly, rather than silently counted twice.
create function private.exclude_timer_review_overlap() returns trigger
 language plpgsql security definer set search_path='' as $$
declare ending timestamptz;
begin
 if new.modo<>'ponto' or new.hora_inicio is null then return new; end if;
 if tg_op='UPDATE' and row(new.hora_inicio,new.hora_fim,new.status) is not distinct from row(old.hora_inicio,old.hora_fim,old.status) then return new; end if;
 ending:=case when new.status='em_andamento' then null else new.hora_fim end;
 if new.status not in ('em_andamento','finalizado') or (new.status='finalizado' and ending is null) then return new; end if;
 if exists(select 1 from public.activity_daily where profile_id=new.profile_id and confirmed_seconds>0
   and tstzrange(first_seen_at,last_seen_at+interval '1 minute','[)') && tstzrange(new.hora_inicio,ending,'[)')) then
  raise exception 'Intervalo já confirmado pela captura antiga; corrija o registro antes de iniciar este cronômetro'; end if;
 if exists(select 1 from public.activity_suggestions where profile_id=new.profile_id and state='confirmado'
   and tstzrange(minute_start,minute_start+interval '1 minute','[)') && tstzrange(new.hora_inicio,ending,'[)')) then
  raise exception 'Intervalo já confirmado por sugestão antiga; corrija o registro antes de iniciar este cronômetro'; end if;
 delete from public.activity_daily where profile_id=new.profile_id and confirmed_seconds=0 and apontamento_id is null
  and tstzrange(first_seen_at,last_seen_at+interval '1 minute','[)') && tstzrange(new.hora_inicio,ending,'[)');
 delete from public.activity_suggestions where profile_id=new.profile_id and state='sugerido'
  and tstzrange(minute_start,minute_start+interval '1 minute','[)') && tstzrange(new.hora_inicio,ending,'[)');
 return new;
end $$;
revoke all on function private.exclude_timer_review_overlap() from public,anon,authenticated;
create trigger trg_exclude_timer_review_overlap after insert or update on public.apontamentos
 for each row execute function private.exclude_timer_review_overlap();
create function private.guard_legacy_suggestion_timer() returns trigger
 language plpgsql security definer set search_path='' as $$
begin
 perform pg_advisory_xact_lock(hashtextextended(new.profile_id::text,0));
 if private.timer_overlaps_capture(new.minute_start,new.minute_start+interval '1 minute') then
  if tg_op='INSERT' and new.state='sugerido' then return null; end if;
  raise exception 'Sugestão coincide com cronômetro manual'; end if;
 return new;
end $$;
revoke all on function private.guard_legacy_suggestion_timer() from public,anon,authenticated;
create trigger trg_guard_suggestion_timer before insert or update on public.activity_suggestions
 for each row execute function private.guard_legacy_suggestion_timer();

-- Lock before legacy confirmation takes a suggestion row lock. Otherwise a
-- concurrent timer start could lock the actor and wait for that same row.
do $lock_legacy$
declare definition text; marker text:='if p_minute_start is null or p_context_key is null';
begin
 select pg_get_functiondef('public.confirm_activity_suggestion(timestamptz,text,uuid,text)'::regprocedure) into definition;
 if position(marker in definition)=0 then raise exception 'Contrato de sugestão antiga mudou; revise a migração de cronômetros'; end if;
 definition:=replace(definition,marker,'perform pg_advisory_xact_lock(hashtextextended(uid::text,0)); '||marker);
 execute definition;
end $lock_legacy$;

commit;
