begin;

-- V2 is a separate source of truth. Never change activity_daily's key/meaning.
create table public.activity_segment_sync_state (
 profile_id uuid not null references public.profiles(id),
 device_id uuid not null,
 last_accepted_sync timestamptz,
 last_payload_hash text,
 received_at timestamptz,
 primary key(profile_id,device_id),
 foreign key(profile_id,device_id) references public.capture_devices(profile_id,device_id)
);

-- The client creates/persists a scope UUID once; first ingestion binds it to
-- exactly one account/device/project. Migration 4 supplies the scope lifecycle.
create table public.project_capture_scope_sessions (
 id uuid primary key,
 profile_id uuid not null references public.profiles(id),
 device_id uuid not null,
 projeto_id uuid not null references public.projetos(id),
 first_seen_at timestamptz not null,
 last_seen_at timestamptz not null,
 unique(id,profile_id,device_id,projeto_id),
 foreign key(profile_id,device_id) references public.capture_devices(profile_id,device_id)
);

create table public.activity_capture_segments (
 profile_id uuid not null references public.profiles(id),
 device_id uuid not null,
 segment_id uuid not null,
 raw_start_at timestamptz not null,
 raw_end_at timestamptz not null,
 raw_interval tstzrange generated always as (tstzrange(raw_start_at,raw_end_at,'[)')) stored,
 raw_active_seconds numeric(18,6) not null,
 raw_active_intervals tstzmultirange not null,
 accounted_intervals tstzmultirange not null default '{}'::tstzmultirange,
 accounted_seconds numeric(18,6) not null default 0,
 context_key text not null,
 context_label text not null,
 projeto_id uuid references public.projetos(id),
 scope_session_id uuid,
 evidence_captured_at timestamptz not null,
 received_at timestamptz not null default now(),
 primary key(profile_id,device_id,segment_id),
 foreign key(profile_id,device_id) references public.capture_devices(profile_id,device_id),
 foreign key(scope_session_id,profile_id,device_id,projeto_id)
  references public.project_capture_scope_sessions(id,profile_id,device_id,projeto_id),
 check(isfinite(raw_start_at) and isfinite(raw_end_at) and raw_end_at>raw_start_at),
 check(raw_active_seconds>=0 and raw_active_seconds<=extract(epoch from(raw_end_at-raw_start_at))),
 check(accounted_seconds>=0 and accounted_seconds<=raw_active_seconds),
 check(scope_session_id is null or projeto_id is not null)
);
create index idx_segments_owner_interval on public.activity_capture_segments(profile_id,device_id,raw_start_at,raw_end_at);
create index idx_segments_interval_gist on public.activity_capture_segments using gist(raw_interval);
create index idx_segments_project on public.activity_capture_segments(projeto_id);

create table public.project_activity_buckets (
 id uuid primary key default gen_random_uuid(),
 profile_id uuid not null references public.profiles(id),
 device_id uuid not null,
 day date not null,
 projeto_id uuid references public.projetos(id),
 context_key text not null,
 review_label text not null,
 accounted_seconds numeric(18,6) not null default 0 check(accounted_seconds>=0),
 apontamento_id uuid unique references public.apontamentos(id) deferrable initially deferred,
 updated_at timestamptz not null default now(),
 unique nulls not distinct(profile_id,device_id,day,projeto_id,context_key),
 foreign key(profile_id,device_id) references public.capture_devices(profile_id,device_id),
 check(projeto_id is not null or apontamento_id is null)
);
create index idx_project_buckets_project_day on public.project_activity_buckets(projeto_id,day);

-- Monotonic tie-breaker for status/archive transitions recorded at the same
-- transaction timestamp. Existing history is preserved; future order is exact.
alter table public.project_status_events add column event_order bigint generated always as identity;
revoke all on sequence public.project_status_events_event_order_seq from public,anon,authenticated;
create index idx_project_status_interval on public.project_status_events(projeto_id,occurred_at,event_order);

create function private.project_interval_is_capturable(p_project uuid,p_profile uuid,p_start timestamptz,p_end timestamptz)
returns boolean language plpgsql security invoker set search_path='' as $$
declare p public.projetos; e public.project_status_events; start_status text; start_unarchived boolean;
begin
 select * into p from public.projetos where id=p_project and created_by=p_profile;
 if not found then return false; end if;
 select * into e from public.project_status_events where projeto_id=p_project and occurred_at<=p_start
 order by occurred_at desc,event_order desc limit 1;
 if found then start_status:=e.estado_novo; start_unarchived:=e.archived_at_novo is null;
 else
  select * into e from public.project_status_events where projeto_id=p_project order by occurred_at,event_order limit 1;
  if found then start_status:=e.estado_anterior; start_unarchived:=e.archived_at_anterior is null;
  else start_status:=p.status; start_unarchived:=p.archived_at is null; end if;
 end if;
 if start_status<>'em_andamento' or not start_unarchived then return false; end if;
 return not exists(select 1 from public.project_status_events where projeto_id=p_project
  and occurred_at>p_start and occurred_at<p_end
  and (estado_novo<>'em_andamento' or archived_at_novo is not null));
end $$;
revoke all on function private.project_interval_is_capturable(uuid,uuid,timestamptz,timestamptz) from public,anon,authenticated;

-- Preserve a computed official entry's identity when a late timer suppresses
-- it completely. Zero is allowed ONLY for a registered, protected V2 source.
alter table public.apontamentos add column capture_bucket_id uuid unique references public.project_activity_buckets(id);
alter table public.apontamentos drop constraint apontamento_finalizado_com_horas;
alter table public.apontamentos add constraint apontamento_finalizado_com_horas check(
 status<>'finalizado' or (horas_gastas is not null and
  (horas_gastas>0 or (horas_gastas=0 and capture_bucket_id is not null)))
);

-- Private transaction capability, not a client-settable GUC. Only the writer
-- creates it, for one authenticated owner + one official entry + one bucket.
create table private.activity_bucket_sync_context (
 transaction_id bigint not null,
 profile_id uuid not null,
 bucket_id uuid not null,
 apontamento_id uuid not null,
 primary key(transaction_id,bucket_id)
);
revoke all on private.activity_bucket_sync_context from public,anon,authenticated;

do $$
declare t text;
begin
 foreach t in array array['activity_segment_sync_state','project_capture_scope_sessions','activity_capture_segments','project_activity_buckets'] loop
  execute format('alter table public.%I enable row level security',t);
  execute format('revoke all on public.%I from public,anon,authenticated',t);
  execute format('grant select on public.%I to authenticated',t);
  execute format('create policy own_segments_read on public.%I for select to authenticated using(profile_id=(select auth.uid()) and (select private.current_role()) is not null)',t);
 end loop;
end $$;

create function private.can_sync_project_bucket(p_entry uuid,p_bucket uuid) returns boolean
language sql stable security definer set search_path='' as $$
 select auth.uid() is not null and private.current_role() is not null and exists(
  select 1 from private.activity_bucket_sync_context c
  join public.project_activity_buckets b on b.id=c.bucket_id
  where c.transaction_id=txid_current() and c.profile_id=auth.uid()
   and b.profile_id=auth.uid() and b.projeto_id is not null
   and c.apontamento_id=p_entry and b.apontamento_id=p_entry and c.bucket_id=p_bucket)
$$;
revoke all on function private.can_sync_project_bucket(uuid,uuid) from public,anon;
grant execute on function private.can_sync_project_bucket(uuid,uuid) to authenticated;

create function private.reconcile_activity_segments(p_profile uuid,p_device uuid,p_days date[]) returns void
language plpgsql security definer set search_path='' as $$
declare
 timers tstzmultirange; b public.project_activity_buckets; entry_id uuid; cid uuid;
begin
 if p_profile is distinct from auth.uid() or private.current_role() is null then raise exception 'Acesso inativo'; end if;
 perform pg_advisory_xact_lock(hashtextextended(p_profile::text,0));
 if coalesce(cardinality(p_days),0)=0 then return; end if;
 -- Manual timers are independent of foreground app/project/device. Their full
 -- historical intervals remain relevant when the agent delivers delayed data.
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
  select projeto_id,day,context_key,
   (array_agg(context_label order by evidence_captured_at desc,segment_id))[1] as label,
   sum(coalesce((select sum(extract(epoch from(upper(r)-lower(r))))
    from unnest(accounted_intervals*tstzmultirange(day_range)) r),0)) as seconds
  from slices group by projeto_id,day,context_key
 )
 insert into public.project_activity_buckets(profile_id,device_id,day,projeto_id,context_key,review_label,accounted_seconds)
 select p_profile,p_device,day,projeto_id,context_key,label,seconds from totals
 on conflict(profile_id,device_id,day,projeto_id,context_key) do update set
  review_label=excluded.review_label,accounted_seconds=excluded.accounted_seconds,updated_at=now();

 for b in select * from public.project_activity_buckets
  where profile_id=p_profile and device_id=p_device and day=any(p_days) and projeto_id is not null order by id
 loop
  if b.apontamento_id is null and b.accounted_seconds=0 then continue; end if;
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
end $$;
revoke all on function private.reconcile_activity_segments(uuid,uuid,date[]) from public,anon,authenticated;

create function private.ingest_activity_segments_v2(p_device uuid,p_captured_at timestamptz,p_segments jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
 uid uuid:=auth.uid(); state_ public.activity_segment_sync_state;
 r record; v record; prior public.activity_capture_segments;
 active_ranges tstzmultirange; seconds numeric; digest text; days date[]; normalized jsonb;
begin
 if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
 if p_device is null or p_captured_at is null or not isfinite(p_captured_at)
  or p_captured_at>now()+interval '5 minutes' or p_captured_at<now()-interval '1 hour' then
  raise exception 'Dispositivo/data de coleta inválidos'; end if;
 if p_segments is null or jsonb_typeof(p_segments)<>'array' or jsonb_array_length(p_segments)>5000
  or pg_column_size(p_segments)>5242880 then raise exception 'Lote inválido'; end if;
 if exists(select 1 from jsonb_array_elements(p_segments) x where jsonb_typeof(x)<>'object') then
  raise exception 'Segmento inválido'; end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
 perform pg_advisory_xact_lock(hashtextextended(uid::text||'/'||p_device::text,1));
 if not exists(select 1 from public.capture_devices where profile_id=uid and device_id=p_device) then
  raise exception 'Computador não vinculado'; end if;
 select coalesce(jsonb_agg(x order by x->>'segment_id'),'[]'::jsonb) into normalized from jsonb_array_elements(p_segments) x;
 digest:=md5(normalized::text);
 insert into public.activity_segment_sync_state(profile_id,device_id) values(uid,p_device) on conflict do nothing;
 select * into state_ from public.activity_segment_sync_state where profile_id=uid and device_id=p_device for update;
 if state_.last_accepted_sync>p_captured_at then raise exception 'Coleta mais recente já recebida'; end if;
 if state_.last_accepted_sync=p_captured_at and state_.last_payload_hash<>digest then
  raise exception 'Versão de coleta já aceita com evidência diferente'; end if;
 if exists(select 1 from jsonb_to_recordset(p_segments) x(segment_id uuid)
   group by segment_id having segment_id is null or count(*)>1) then raise exception 'Identidade de segmento ausente ou repetida'; end if;

 -- Bound total interval work as well as JSON bytes and segment count.
 if (select coalesce(sum(case when jsonb_typeof(x->'active_intervals')='array'
   then jsonb_array_length(x->'active_intervals') else 0 end),0) from jsonb_array_elements(p_segments) x)>10000 then
  raise exception 'Muitos intervalos ativos'; end if;
 for r in select * from jsonb_to_recordset(p_segments) as x(segment_id uuid,start_at timestamptz,end_at timestamptz,
  active_seconds numeric,active_intervals jsonb,context_key text,context_label text,project_id uuid,scope_session_id uuid)
 loop
  if r.start_at is null or r.end_at is null or not isfinite(r.start_at) or not isfinite(r.end_at)
   or r.end_at<=r.start_at or r.end_at-r.start_at>interval '24 hours' or r.end_at>p_captured_at
   or (r.start_at at time zone 'America/Sao_Paulo')::date<(now() at time zone 'America/Sao_Paulo')::date-7
   or r.active_seconds is null or r.active_seconds<0 or r.active_seconds>'86400'::numeric
   or r.active_seconds>extract(epoch from(r.end_at-r.start_at))
   or r.context_key is null or r.context_key !~ '^(site|app|project|legacy):[a-z0-9._:-]+$'
   or length(r.context_key)>180 or nullif(btrim(r.context_label),'') is null or length(r.context_label)>160
   or (r.scope_session_id is not null and r.project_id is null) then raise exception 'Segmento inválido'; end if;
  if r.project_id is not null and not private.project_interval_is_capturable(r.project_id,uid,r.start_at,r.end_at) then
   raise exception 'Projeto indisponível no intervalo capturado'; end if;
  if r.active_intervals is null then
   if r.active_seconds=0 then active_ranges:='{}'::tstzmultirange;
   elsif r.active_seconds=extract(epoch from(r.end_at-r.start_at)) then active_ranges:=tstzmultirange(tstzrange(r.start_at,r.end_at,'[)'));
   else raise exception 'Atividade parcial exige intervalos ativos exatos'; end if;
  else
   if jsonb_typeof(r.active_intervals)<>'array' or jsonb_array_length(r.active_intervals)>100
    or exists(select 1 from jsonb_array_elements(r.active_intervals) x where jsonb_typeof(x)<>'object') then
    raise exception 'Intervalos ativos inválidos'; end if;
   for v in select * from jsonb_to_recordset(r.active_intervals) x(start_at timestamptz,end_at timestamptz) loop
    if v.start_at is null or v.end_at is null or not isfinite(v.start_at) or not isfinite(v.end_at)
     or v.start_at<r.start_at or v.end_at>r.end_at or v.end_at<=v.start_at then raise exception 'Intervalo ativo fora do segmento'; end if;
   end loop;
   select coalesce(range_agg(tstzrange(x.start_at,x.end_at,'[)')),'{}'::tstzmultirange),
    coalesce(sum(extract(epoch from(x.end_at-x.start_at))),0)
   into active_ranges,seconds from jsonb_to_recordset(r.active_intervals) x(start_at timestamptz,end_at timestamptz);
   if abs(seconds-r.active_seconds)>0.000001 or abs(seconds-coalesce((select sum(extract(epoch from(upper(q)-lower(q)))) from unnest(active_ranges) q),0))>0.000001 then
    raise exception 'Intervalos ativos sobrepostos ou duração divergente'; end if;
  end if;
  select * into prior from public.activity_capture_segments where profile_id=uid and device_id=p_device and segment_id=r.segment_id;
  if found then
   if prior.raw_start_at<>r.start_at or prior.context_key<>r.context_key
    or prior.projeto_id is distinct from r.project_id or prior.scope_session_id is distinct from r.scope_session_id then
    raise exception 'Identidade estável não pode ser reutilizada para outro segmento'; end if;
   days:=array(select distinct d from unnest(coalesce(days,'{}'::date[]) || array(
    select g::date from generate_series((prior.raw_start_at at time zone 'America/Sao_Paulo')::date::timestamp,
      ((prior.raw_end_at-interval '1 microsecond') at time zone 'America/Sao_Paulo')::date::timestamp,interval '1 day') g)) d);
  end if;
  days:=array(select distinct d from unnest(coalesce(days,'{}'::date[]) || array(
    select g::date from generate_series((r.start_at at time zone 'America/Sao_Paulo')::date::timestamp,
      ((r.end_at-interval '1 microsecond') at time zone 'America/Sao_Paulo')::date::timestamp,interval '1 day') g)) d);
  if r.scope_session_id is not null then
   insert into public.project_capture_scope_sessions(id,profile_id,device_id,projeto_id,first_seen_at,last_seen_at)
    values(r.scope_session_id,uid,p_device,r.project_id,r.start_at,r.end_at)
    on conflict(id) do update set first_seen_at=least(public.project_capture_scope_sessions.first_seen_at,excluded.first_seen_at),
      last_seen_at=greatest(public.project_capture_scope_sessions.last_seen_at,excluded.last_seen_at)
    where public.project_capture_scope_sessions.profile_id=uid and public.project_capture_scope_sessions.device_id=p_device
      and public.project_capture_scope_sessions.projeto_id=r.project_id;
   if not found then raise exception 'Sessão de escopo pertence a outra conta/dispositivo/projeto'; end if;
  end if;
  insert into public.activity_capture_segments(profile_id,device_id,segment_id,raw_start_at,raw_end_at,raw_active_seconds,
   raw_active_intervals,context_key,context_label,projeto_id,scope_session_id,evidence_captured_at)
  values(uid,p_device,r.segment_id,r.start_at,r.end_at,r.active_seconds,active_ranges,r.context_key,btrim(r.context_label),r.project_id,r.scope_session_id,p_captured_at)
  on conflict(profile_id,device_id,segment_id) do update set raw_end_at=excluded.raw_end_at,
   raw_active_seconds=excluded.raw_active_seconds,raw_active_intervals=excluded.raw_active_intervals,
   accounted_seconds=0,accounted_intervals='{}'::tstzmultirange,
   context_label=excluded.context_label,evidence_captured_at=excluded.evidence_captured_at,received_at=now();
 end loop;

 if exists(select 1 from public.activity_daily where profile_id=uid and day=any(days) and confirmed_seconds>0) then
  raise exception 'Dia já contabilizado pela captura V1; não misture fontes'; end if;
 if exists(select 1 from public.activity_capture_segments a join public.activity_capture_segments b
  on a.profile_id=b.profile_id and a.device_id=b.device_id and a.segment_id<b.segment_id and a.raw_interval && b.raw_interval
  where a.profile_id=uid and a.device_id=p_device
   and exists(select 1 from unnest(days) d where a.raw_interval &&
    tstzrange(d::timestamp at time zone 'America/Sao_Paulo',(d+1)::timestamp at time zone 'America/Sao_Paulo','[)')))
  then raise exception 'Segmentos brutos sobrepostos'; end if;
 -- Independent combined cap: all contexts/projects, exact active pieces per minute.
 if exists(with pieces as (
  select q*tstzrange(d::timestamp at time zone 'America/Sao_Paulo',(d+1)::timestamp at time zone 'America/Sao_Paulo','[)') as q
  from public.activity_capture_segments s cross join unnest(days) d cross join lateral unnest(s.raw_active_intervals) q
  where s.profile_id=uid and s.device_id=p_device
   and s.raw_interval && tstzrange(d::timestamp at time zone 'America/Sao_Paulo',(d+1)::timestamp at time zone 'America/Sao_Paulo','[)')
   and q && tstzrange(d::timestamp at time zone 'America/Sao_Paulo',(d+1)::timestamp at time zone 'America/Sao_Paulo','[)')
 ), minutes as (
  select g as minute_start,q*tstzrange(g,g+interval '1 minute','[)') as part
  from pieces cross join lateral generate_series(date_trunc('minute',lower(q)),
   date_trunc('minute',upper(q)-interval '1 microsecond'),interval '1 minute') g
 ) select 1 from minutes group by minute_start having sum(extract(epoch from(upper(part)-lower(part))))>60.000001) then
  raise exception 'Mais de 60 segundos ativos no mesmo minuto'; end if;
 perform private.reconcile_activity_segments(uid,p_device,days);
 update public.activity_segment_sync_state set last_accepted_sync=p_captured_at,last_payload_hash=digest,received_at=now()
  where profile_id=uid and device_id=p_device;
 return jsonb_build_object('accepted',true,'segments_received',jsonb_array_length(p_segments),'last_accepted_sync',p_captured_at,
  'accounted_seconds',(select coalesce(sum(accounted_seconds),0) from public.project_activity_buckets where profile_id=uid and device_id=p_device));
end $$;
revoke all on function private.ingest_activity_segments_v2(uuid,timestamptz,jsonb) from public,anon;
grant execute on function private.ingest_activity_segments_v2(uuid,timestamptz,jsonb) to authenticated;
create function public.ingest_activity_segments_v2(p_device uuid,p_captured_at timestamptz,p_segments jsonb)
returns jsonb language sql security invoker set search_path='' as $$
 select private.ingest_activity_segments_v2(p_device,p_captured_at,p_segments)
$$;
revoke all on function public.ingest_activity_segments_v2(uuid,timestamptz,jsonb) from public,anon;
grant execute on function public.ingest_activity_segments_v2(uuid,timestamptz,jsonb) to authenticated;

-- Serialize manual timer changes BEFORE taking entry row locks, with the same
-- person lock used by v1/v2. An AFTER trigger recalculates existing V2 evidence.
-- Statement trigger locks the actor before UPDATE/DELETE acquire any row locks.
create function private.lock_activity_actor() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 if auth.uid() is not null then perform pg_advisory_xact_lock(hashtextextended(auth.uid()::text,0)); end if;
 return null;
end $$;
revoke all on function private.lock_activity_actor() from public,anon,authenticated;
create trigger trg_activity_actor_lock before insert or update or delete on public.apontamentos
 for each statement execute function private.lock_activity_actor();

create function private.reconcile_after_timer() returns trigger
language plpgsql security definer set search_path='' as $$
declare person uuid; d record; days date[]; affected tstzmultirange:='{}'::tstzmultirange;
begin
 if tg_op='UPDATE' and row(new.modo,new.status,new.hora_inicio,new.hora_fim) is not distinct from row(old.modo,old.status,old.hora_inicio,old.hora_fim) then return new; end if;
 if tg_op='INSERT' then if new.modo<>'ponto' then return new; end if; person:=new.profile_id;
 elsif tg_op='DELETE' then if old.modo<>'ponto' then return old; end if; person:=old.profile_id;
 else if new.modo<>'ponto' and old.modo<>'ponto' then return new; end if; person:=new.profile_id; end if;
 if person is distinct from auth.uid() then raise exception 'Somente o titular pode alterar intervalos do cronômetro'; end if;
 if tg_op<>'INSERT' and old.modo='ponto' and old.hora_inicio is not null
   and (old.status='em_andamento' or old.hora_fim is not null) then
  affected:=affected+tstzmultirange(tstzrange(old.hora_inicio,
   case when old.status='em_andamento' then null else old.hora_fim end,'[)')); end if;
 if tg_op<>'DELETE' and new.modo='ponto' and new.hora_inicio is not null
   and (new.status='em_andamento' or new.hora_fim is not null) then
  affected:=affected+tstzmultirange(tstzrange(new.hora_inicio,
   case when new.status='em_andamento' then null else new.hora_fim end,'[)')); end if;
 for d in select distinct device_id from public.activity_capture_segments
  where profile_id=person and raw_interval && affected loop
  select array_agg(distinct g::date) into days from public.activity_capture_segments s cross join lateral
   generate_series((s.raw_start_at at time zone 'America/Sao_Paulo')::date::timestamp,
    ((s.raw_end_at-interval '1 microsecond') at time zone 'America/Sao_Paulo')::date::timestamp,interval '1 day') g
   where s.profile_id=person and s.device_id=d.device_id and s.raw_interval && affected;
  perform private.reconcile_activity_segments(person,d.device_id,days);
 end loop;
 if tg_op='DELETE' then return old; else return new; end if;
end $$;
revoke all on function private.reconcile_after_timer() from public,anon,authenticated;
create trigger trg_reconcile_after_timer after insert or update or delete on public.apontamentos
 for each row execute function private.reconcile_after_timer();

-- Preserve the current approved-entry rules, adding only registered V2 sync.
CREATE OR REPLACE FUNCTION public.checar_acesso_apontamento()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare project_client uuid; reviewer boolean; daily public.activity_daily; bucket public.project_activity_buckets;
begin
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
  if old.approval_status='aprovado' then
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
end $function$;

CREATE OR REPLACE FUNCTION public.ingest_activity_day(p_device uuid, p_day date, p_captured_at timestamp with time zone, p_rows jsonb)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare uid uuid:=auth.uid(); n integer;
begin
 if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
 if p_device is null or p_day is null or p_captured_at is null or p_rows is null then raise exception 'Parâmetros obrigatórios'; end if;
 if p_day>(now() at time zone 'America/Sao_Paulo')::date or p_day<(now() at time zone 'America/Sao_Paulo')::date-7 then raise exception 'Data fora dos últimos 7 dias'; end if;
 if p_captured_at>now()+interval '5 minutes' or p_captured_at<now()-interval '1 hour' then raise exception 'Coleta expirada'; end if;
 if jsonb_typeof(p_rows)<>'array' or jsonb_array_length(p_rows)>5000 then raise exception 'Lote inválido'; end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
 insert into public.capture_devices(profile_id,device_id) values(uid,p_device) on conflict(profile_id) do nothing;
 if not exists(select 1 from public.capture_devices where profile_id=uid and device_id=p_device) then raise exception 'Computador não vinculado'; end if;
 if exists(select 1 from public.project_activity_buckets where profile_id=uid and day=p_day) then
  raise exception 'Dia já usa captura V2; não misture fontes'; end if;
 if exists(select 1 from public.capture_days where profile_id=uid and day=p_day and captured_at>p_captured_at) then raise exception 'Coleta mais recente já recebida'; end if;
 if exists(
  select 1 from jsonb_to_recordset(p_rows) as r(minute_start timestamptz,active_seconds numeric,context_key text,context_label text,app text,project_hint text)
  where r.minute_start is null or (r.minute_start at time zone 'America/Sao_Paulo')::date<>p_day
   or r.minute_start>p_captured_at or r.active_seconds is null or r.active_seconds<=0 or r.active_seconds>60
   or r.context_key is null or r.context_key !~ '^(site|app|project|legacy):[a-z0-9._:-]+$'
   or length(r.context_key)>180 or nullif(btrim(r.context_label),'') is null or length(r.context_label)>160
   or nullif(btrim(r.app),'') is null or length(r.app)>80
   or r.project_hint not in ('Pactum Logista Hub','Hour Counter','A classificar')
 ) then raise exception 'Lote contém contexto inválido'; end if;
 if exists(
  select 1 from jsonb_to_recordset(p_rows) as r(minute_start timestamptz,active_seconds numeric)
  group by minute_start having sum(active_seconds)>60.001
 ) then raise exception 'Mais de 60 segundos no mesmo minuto'; end if;

 delete from public.activity_daily d
 where d.profile_id=uid and d.day=p_day and d.confirmed_seconds=0 and d.apontamento_id is null;

 with source_rows as (
  select r.minute_start,r.active_seconds,r.context_label,r.app,r.project_hint,
   regexp_replace(r.context_key,'^(site:[a-z0-9.-]+):[0-9a-f]{16}$','\1') as raw_key
  from jsonb_to_recordset(p_rows) as r(minute_start timestamptz,active_seconds numeric,context_key text,context_label text,app text,project_hint text)
 ), normalized as (
  select minute_start,active_seconds,context_label,app,project_hint,
   case
    when raw_key='site:localhost' and context_label ~* 'hour[ -]?counter' then 'project:hour-counter'
    when raw_key='site:preview--logistica-pactum.lovable.app' then 'project:pactum'
    when raw_key='site:claude.ai' then 'app:claude.exe'
    when raw_key='site:cursor.com' then 'app:cursor.exe'
    when raw_key in ('site:chatgpt.com','site:openai.com') then 'app:chatgpt.exe'
    else raw_key end as stable_key
  from source_rows
  where not (
   raw_key in ('app:applicationframehost.exe','app:chatgptinstaller.exe','app:searchhost.exe',
    'app:startmenuexperiencehost.exe','app:shellhost.exe','app:shellexperiencehost.exe',
    'app:pickerhost.exe','app:openwith.exe','app:unknown')
   or raw_key ~ '^app:.*setup.*\.tmp$'
   or raw_key in ('site:bing.com','site:www.bing.com','site:google.com','site:www.google.com',
    'site:duckduckgo.com','site:search.yahoo.com')
   or context_label ~* '\m(pesquisar|login)\M'
  )
 ), aggregate_rows as (
  select stable_key,(array_agg(context_label order by minute_start desc))[1] as context_label,
   (array_agg(app order by minute_start desc))[1] as app,
   (array_agg(project_hint order by minute_start desc))[1] as project_hint,
   sum(active_seconds)::numeric(12,3) as detected_seconds,
   min(minute_start) as first_seen_at,max(minute_start) as last_seen_at
  from normalized group by stable_key
 )
 insert into public.activity_daily(profile_id,day,context_key,context_label,app,project_hint,detected_seconds,first_seen_at,last_seen_at)
 select uid,p_day,stable_key,context_label,app,project_hint,detected_seconds,first_seen_at,last_seen_at from aggregate_rows
 on conflict(profile_id,day,context_key) do update set
  context_label=excluded.context_label,app=excluded.app,project_hint=excluded.project_hint,
  detected_seconds=greatest(excluded.detected_seconds,public.activity_daily.confirmed_seconds),
  first_seen_at=excluded.first_seen_at,last_seen_at=excluded.last_seen_at,updated_at=now();
 get diagnostics n=row_count;
 insert into public.capture_days(profile_id,day,captured_at) values(uid,p_day,p_captured_at)
 on conflict(profile_id,day) do update set captured_at=excluded.captured_at;
 return n;
end $function$;

CREATE OR REPLACE FUNCTION public.confirm_daily_activity(p_day date, p_context_key text, p_title text, p_projeto_id uuid DEFAULT NULL::uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare uid uuid:=auth.uid(); activity public.activity_daily; clean_title text:=nullif(btrim(p_title),''); project_client uuid; entry_id uuid;
begin
 if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
 if p_day is null or p_context_key is null or clean_title is null or length(clean_title)>160 then raise exception 'Título inválido'; end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
 if exists(select 1 from public.project_activity_buckets where profile_id=uid and day=p_day) then
  raise exception 'Dia já usa captura V2; não confirme novamente pela V1'; end if;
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
end $function$;


commit;
