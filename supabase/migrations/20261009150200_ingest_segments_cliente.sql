-- supabase/migrations/20261009150200_ingest_segments_cliente.sql
begin;

create or replace function private.ingest_activity_segments_v2(p_device uuid,p_captured_at timestamptz,p_segments jsonb)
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

 if (select coalesce(sum(case when jsonb_typeof(x->'active_intervals')='array'
   then jsonb_array_length(x->'active_intervals') else 0 end),0) from jsonb_array_elements(p_segments) x)>10000 then
  raise exception 'Muitos intervalos ativos'; end if;
 for r in select * from jsonb_to_recordset(p_segments) as x(segment_id uuid,start_at timestamptz,end_at timestamptz,
  active_seconds numeric,active_intervals jsonb,context_key text,context_label text,project_id uuid,scope_session_id uuid,client_id uuid)
 loop
  if r.start_at is null or r.end_at is null or not isfinite(r.start_at) or not isfinite(r.end_at)
   or r.end_at<=r.start_at or r.end_at-r.start_at>interval '24 hours' or r.end_at>p_captured_at
   or (r.start_at at time zone 'America/Sao_Paulo')::date<(now() at time zone 'America/Sao_Paulo')::date-7
   or r.active_seconds is null or r.active_seconds<0 or r.active_seconds>'86400'::numeric
   or r.active_seconds>extract(epoch from(r.end_at-r.start_at))
   or r.context_key is null or r.context_key !~ '^(site|app|project|legacy):[a-z0-9._:-]+$'
   or length(r.context_key)>180 or nullif(btrim(r.context_label),'') is null or length(r.context_label)>160
   or (r.scope_session_id is not null and r.project_id is null)
   or (r.client_id is not null and r.project_id is null) then raise exception 'Segmento inválido'; end if;
  if r.project_id is not null and not private.project_interval_is_capturable(r.project_id,uid,r.start_at,r.end_at) then
   raise exception 'Projeto indisponível no intervalo capturado'; end if;
  if r.client_id is not null
     and not exists(select 1 from public.activity_capture_segments pr
      where pr.profile_id=uid and pr.device_id=p_device and pr.segment_id=r.segment_id
       and pr.projeto_id=r.project_id and pr.cliente_id=r.client_id
       and pr.scope_session_id is not distinct from r.scope_session_id)
     and not exists(select 1 from public.projeto_clientes pc
      where pc.projeto_id=r.project_id and pc.cliente_id=r.client_id and pc.created_by=uid) then
   raise exception 'Cliente não vinculado a este projeto'; end if;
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
    or prior.projeto_id is distinct from r.project_id or prior.scope_session_id is distinct from r.scope_session_id
    or prior.cliente_id is distinct from r.client_id then
    raise exception 'Identidade estável não pode ser reutilizada para outro segmento'; end if;
   days:=array(select distinct d from unnest(coalesce(days,'{}'::date[]) || array(
    select g::date from generate_series((prior.raw_start_at at time zone 'America/Sao_Paulo')::date::timestamp,
      ((prior.raw_end_at-interval '1 microsecond') at time zone 'America/Sao_Paulo')::date::timestamp,interval '1 day') g)) d);
  end if;
  days:=array(select distinct d from unnest(coalesce(days,'{}'::date[]) || array(
    select g::date from generate_series((r.start_at at time zone 'America/Sao_Paulo')::date::timestamp,
      ((r.end_at-interval '1 microsecond') at time zone 'America/Sao_Paulo')::date::timestamp,interval '1 day') g)) d);
  if r.scope_session_id is not null then
   insert into public.project_capture_scope_sessions(id,profile_id,device_id,projeto_id,cliente_id,first_seen_at,last_seen_at)
    values(r.scope_session_id,uid,p_device,r.project_id,r.client_id,r.start_at,r.end_at)
    on conflict(id) do update set first_seen_at=least(public.project_capture_scope_sessions.first_seen_at,excluded.first_seen_at),
      last_seen_at=greatest(public.project_capture_scope_sessions.last_seen_at,excluded.last_seen_at)
    where public.project_capture_scope_sessions.profile_id=uid and public.project_capture_scope_sessions.device_id=p_device
      and public.project_capture_scope_sessions.projeto_id=r.project_id
      and public.project_capture_scope_sessions.cliente_id is not distinct from r.client_id;
   if not found then raise exception 'Sessão de escopo pertence a outra conta/dispositivo/projeto/cliente'; end if;
  end if;
  insert into public.activity_capture_segments(profile_id,device_id,segment_id,raw_start_at,raw_end_at,raw_active_seconds,
   raw_active_intervals,context_key,context_label,projeto_id,cliente_id,scope_session_id,evidence_captured_at)
  values(uid,p_device,r.segment_id,r.start_at,r.end_at,r.active_seconds,active_ranges,r.context_key,btrim(r.context_label),r.project_id,r.client_id,r.scope_session_id,p_captured_at)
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

commit;
