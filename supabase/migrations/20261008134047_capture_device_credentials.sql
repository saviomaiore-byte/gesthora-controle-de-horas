begin;
create table private.capture_device_credentials (
 id uuid primary key default gen_random_uuid(),
 profile_id uuid not null references public.profiles(id),
 device_id uuid not null,
 attempt_id uuid not null unique,
 secret_hash text not null unique check(secret_hash ~ '^[0-9a-f]{64}$'),
 consent_version text not null check(consent_version='native-v1'),
 consent_at timestamptz not null default now(),
 expires_at timestamptz not null default now()+interval '5 minutes',
 activated_at timestamptz,
 revoked_at timestamptz,
 last_seen_at timestamptz,
 foreign key(profile_id,device_id) references public.capture_devices(profile_id,device_id)
);
create unique index capture_device_one_live on private.capture_device_credentials(device_id) where revoked_at is null;
create index capture_device_owner on private.capture_device_credentials(profile_id);
alter table private.capture_device_credentials enable row level security;
revoke all on private.capture_device_credentials from public,anon,authenticated;

create function public.authorize_capture_device(p_device uuid,p_attempt uuid,p_secret_hash text,p_consent_version text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); c private.capture_device_credentials;
begin
 if uid is null or not exists(select 1 from public.profiles where id=uid and active) then raise exception 'Acesso inativo'; end if;
 if p_device is null or p_attempt is null or p_secret_hash is null or p_secret_hash !~ '^[0-9a-f]{64}$' or p_consent_version is distinct from 'native-v1' then raise exception 'Autorização inválida'; end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
 perform pg_advisory_xact_lock(hashtextextended(p_device::text,42));
 if exists(select 1 from public.capture_devices where device_id=p_device and profile_id<>uid) then raise exception 'Conta incompatível'; end if;
 insert into public.capture_devices(profile_id,device_id) values(uid,p_device) on conflict(profile_id) do nothing;
 if not exists(select 1 from public.capture_devices where profile_id=uid and device_id=p_device) then raise exception 'Computador diferente já vinculado'; end if;
 select * into c from private.capture_device_credentials where attempt_id=p_attempt for update;
 if found then
  if c.profile_id<>uid or c.device_id<>p_device or c.secret_hash<>p_secret_hash then raise exception 'Tentativa incompatível'; end if;
  if c.revoked_at is not null or (c.activated_at is null and c.expires_at<=clock_timestamp()) then raise exception 'Tentativa expirada ou revogada'; end if;
  return jsonb_build_object('ok',true,'credential_id',c.id,'expires_at',c.expires_at);
 end if;
 update private.capture_device_credentials set revoked_at=clock_timestamp()
 where device_id=p_device and profile_id=uid and activated_at is null and revoked_at is null and expires_at<=clock_timestamp();
 if exists(select 1 from private.capture_device_credentials where device_id=p_device and revoked_at is null) then raise exception 'Vínculo em andamento ou ativo'; end if;
 insert into private.capture_device_credentials(profile_id,device_id,attempt_id,secret_hash,consent_version)
 values(uid,p_device,p_attempt,p_secret_hash,p_consent_version) returning * into c;
 return jsonb_build_object('ok',true,'credential_id',c.id,'expires_at',c.expires_at);
end $$;
revoke all on function public.authorize_capture_device(uuid,uuid,text,text) from public,anon;
grant execute on function public.authorize_capture_device(uuid,uuid,text,text) to authenticated;

create function private.capture_secret_matches(p_hash text,p_secret text) returns boolean
language sql immutable set search_path='' as $$
 select coalesce(length(p_secret)=43 and p_secret ~ '^[A-Za-z0-9_-]{43}$'
 and p_hash=encode(sha256(convert_to(p_secret,'UTF8')),'hex'),false)
$$;
revoke all on function private.capture_secret_matches(text,text) from public,anon,authenticated;

create function public.activate_capture_device(p_device uuid,p_attempt uuid,p_secret text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare c private.capture_device_credentials;
begin
 select * into c from private.capture_device_credentials where attempt_id=p_attempt and device_id=p_device for update;
 if not found or not private.capture_secret_matches(c.secret_hash,p_secret) then return jsonb_build_object('ok',false,'state','unauthorized'); end if;
 if c.revoked_at is not null then return jsonb_build_object('ok',false,'state','revoked'); end if;
 if not exists(select 1 from public.profiles where id=c.profile_id and active) then return jsonb_build_object('ok',false,'state','inactive'); end if;
 if c.activated_at is null and c.expires_at<=clock_timestamp() then return jsonb_build_object('ok',false,'state','expired'); end if;
 update private.capture_device_credentials set activated_at=coalesce(activated_at,clock_timestamp()),last_seen_at=clock_timestamp() where id=c.id;
 return jsonb_build_object('ok',true,'state','active','credential_id',c.id,'device_id',c.device_id,'user_id',c.profile_id);
end $$;
revoke all on function public.activate_capture_device(uuid,uuid,text) from public;
grant execute on function public.activate_capture_device(uuid,uuid,text) to anon,authenticated;

create function private.require_capture_device(p_credential uuid,p_secret text)
returns table(profile_id uuid,device_id uuid,state text) language plpgsql security definer set search_path='' as $$
declare c private.capture_device_credentials;
begin
 -- Check the secret before taking account locks, then use enrollment's lock order.
 select * into c from private.capture_device_credentials where id=p_credential;
 if not found or not private.capture_secret_matches(c.secret_hash,p_secret) then return query select null::uuid,null::uuid,'unauthorized'::text;return;end if;
 perform pg_advisory_xact_lock(hashtextextended(c.profile_id::text,0));
 -- Re-read under row lock: a revocation may have committed while we waited.
 select * into c from private.capture_device_credentials where id=p_credential for update;
 if not found or not private.capture_secret_matches(c.secret_hash,p_secret) then return query select null::uuid,null::uuid,'unauthorized'::text;return;end if;
 if c.revoked_at is not null then return query select null::uuid,null::uuid,'revoked'::text;return;end if;
 if c.activated_at is null then return query select null::uuid,null::uuid,'pending'::text;return;end if;
 if not exists(select 1 from public.profiles p where p.id=c.profile_id and p.active) then return query select null::uuid,null::uuid,'inactive'::text;return;end if;
 update private.capture_device_credentials set last_seen_at=clock_timestamp() where id=c.id;
 return query select c.profile_id,c.device_id,'active'::text;
end $$;
revoke all on function private.require_capture_device(uuid,text) from public,anon,authenticated;

create function public.capture_device_heartbeat(p_credential uuid,p_secret text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare identity_ record;
begin
 select * into identity_ from private.require_capture_device(p_credential,p_secret);
 if identity_.state<>'active' then return jsonb_build_object('ok',false,'state',identity_.state); end if;
 return jsonb_build_object('ok',true,'state','active','user_id',identity_.profile_id,'device_id',identity_.device_id,'server_time',clock_timestamp());
end $$;
revoke all on function public.capture_device_heartbeat(uuid,text) from public;
grant execute on function public.capture_device_heartbeat(uuid,text) to anon,authenticated;

create function public.revoke_capture_device(p_credential uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
begin
 if auth.uid() is null or not exists(select 1 from public.profiles where id=auth.uid() and active) then return jsonb_build_object('ok',false,'state','unauthorized');end if;
 update private.capture_device_credentials set revoked_at=coalesce(revoked_at,clock_timestamp()) where id=p_credential and profile_id=auth.uid();
 return jsonb_build_object('ok',found,'state',case when found then 'revoked' else 'unauthorized' end);
end $$;
revoke all on function public.revoke_capture_device(uuid) from public,anon;
grant execute on function public.revoke_capture_device(uuid) to authenticated;

create function public.get_capture_device_status() returns jsonb language plpgsql security definer set search_path='' as $$
declare c private.capture_device_credentials;
begin
 if auth.uid() is null or not exists(select 1 from public.profiles where id=auth.uid() and active) then return jsonb_build_object('ok',false,'state','unauthorized');end if;
 select * into c from private.capture_device_credentials where profile_id=auth.uid() order by consent_at desc limit 1;
 if not found then return jsonb_build_object('ok',false,'state','unpaired'); end if;
 return jsonb_build_object('ok',true,'credential_id',c.id,'device_id',c.device_id,'state',
 case when c.revoked_at is not null then 'revoked' when c.activated_at is not null then 'active' when c.expires_at<=clock_timestamp() then 'expired' else 'pending' end,'last_seen_at',c.last_seen_at);
end $$;
revoke all on function public.get_capture_device_status() from public,anon;
grant execute on function public.get_capture_device_status() to authenticated;

-- Explicit actor cores extracted from the latest installed business rules.
create function private.ingest_activity_day_core_for(p_profile uuid, p_device uuid, p_day date, p_captured_at timestamp with time zone, p_rows jsonb)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
as $core$
declare uid uuid:=p_profile; n integer;
begin
 if uid is null or (select role from public.profiles where id=p_profile and active) is null then raise exception 'Acesso inativo'; end if;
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
 ), normalized_minutes as (
  -- Different raw URL hashes can normalize to one context in the same minute.
  -- Aggregate them before applying the window debit exactly once.
  select minute_start,stable_key,sum(active_seconds) as active_seconds,
   (array_agg(context_label order by context_label))[1] as context_label,
   (array_agg(app order by app))[1] as app,
   (array_agg(project_hint order by project_hint))[1] as project_hint
  from normalized group by minute_start,stable_key
 ), unsuppressed as (
  select n.minute_start,n.context_label,n.app,n.project_hint,n.stable_key,
   greatest(0,n.active_seconds-greatest(
    coalesce((select sum(extract(epoch from(upper(r)-lower(r)))) from private.legacy_timer_overlap_debits d,
     lateral unnest(d.covered*tstzmultirange(tstzrange(n.minute_start,n.minute_start+interval '1 minute','[)'))) r
     where d.profile_id=uid and d.source_kind='daily' and d.source_key=p_day::text||'/'||n.stable_key),0),
    -- Each suggestion has distinct raw identity. Its actual debit, rather than
    -- repeatedly subtracting a shared window, survives normalized key collisions.
    coalesce((select sum(d.debited_seconds) from private.legacy_timer_overlap_debits d
     where d.profile_id=uid and d.source_kind='suggestion'
      and d.canonical_key=extract(epoch from n.minute_start)::text||'/'||n.stable_key),0)
   )) as active_seconds
  from normalized_minutes n
 ), aggregate_rows as (
  select stable_key,(array_agg(context_label order by minute_start desc))[1] as context_label,
   (array_agg(app order by minute_start desc))[1] as app,
   (array_agg(project_hint order by minute_start desc))[1] as project_hint,
   sum(active_seconds)::numeric(12,3) as detected_seconds,
   min(minute_start) as first_seen_at,max(minute_start) as last_seen_at
  from unsuppressed where active_seconds>0 group by stable_key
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
end $core$;
revoke all on function private.ingest_activity_day_core_for(uuid,uuid,date,timestamp with time zone,jsonb) from public,anon,authenticated;
create function private.timer_overlaps_capture_for(p_profile uuid, p_start timestamptz,p_end timestamptz) returns boolean
 language sql stable security definer set search_path='' as $core$
 select p_profile is not null and (select role from public.profiles where id=p_profile and active) is not null and exists(
  select 1 from public.apontamentos a where a.profile_id=p_profile and a.modo='ponto'
   and a.hora_inicio is not null and (a.status='em_andamento' or (a.status='finalizado' and a.hora_fim is not null))
   and tstzrange(a.hora_inicio,case when a.status='em_andamento' then null else a.hora_fim end,'[)')
     && tstzrange(p_start,p_end,'[)'))
$core$;
revoke all on function private.timer_overlaps_capture_for(uuid,timestamptz,timestamptz) from public,anon,authenticated;
create function private.ingest_activity_day_for(p_profile uuid, p_device uuid,p_day date,p_captured_at timestamptz,p_rows jsonb)
 returns integer language plpgsql security definer set search_path='' as $core$
declare n integer; filtered jsonb;
begin
 -- Validate even the discarded rows and retain the old transaction/day guards.
 n:=private.ingest_activity_day_core_for(p_profile,p_device,p_day,p_captured_at,p_rows);
 select coalesce(jsonb_agg(x),'[]'::jsonb) into filtered from jsonb_array_elements(p_rows) x
  where not private.timer_overlaps_capture_for(p_profile,(x->>'minute_start')::timestamptz,
    (x->>'minute_start')::timestamptz+interval '1 minute');
 if filtered<>p_rows then
  n:=private.ingest_activity_day_core_for(p_profile,p_device,p_day,p_captured_at,filtered);
 end if;
 return n;
end $core$;
revoke all on function private.ingest_activity_day_for(uuid,uuid,date,timestamptz,jsonb) from public,anon,authenticated;
create function private.ingest_activity_segments_for(p_profile uuid, p_device uuid,p_captured_at timestamptz,p_segments jsonb)
returns jsonb language plpgsql security definer set search_path='' as $core$
declare
 uid uuid:=p_profile; state_ public.activity_segment_sync_state;
 r record; v record; prior public.activity_capture_segments;
 active_ranges tstzmultirange; seconds numeric; digest text; days date[]; normalized jsonb;
begin
 if uid is null or (select role from public.profiles where id=p_profile and active) is null then raise exception 'Acesso inativo'; end if;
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
 perform private.reconcile_activity_segments_for(uid,p_device,days);
 update public.activity_segment_sync_state set last_accepted_sync=p_captured_at,last_payload_hash=digest,received_at=now()
  where profile_id=uid and device_id=p_device;
 return jsonb_build_object('accepted',true,'segments_received',jsonb_array_length(p_segments),'last_accepted_sync',p_captured_at,
  'accounted_seconds',(select coalesce(sum(accounted_seconds),0) from public.project_activity_buckets where profile_id=uid and device_id=p_device));
end $core$;
revoke all on function private.ingest_activity_segments_for(uuid,uuid,timestamptz,jsonb) from public,anon,authenticated;
create function private.reconcile_activity_segments_for(p_profile uuid,p_device uuid,p_days date[]) returns void
language plpgsql security definer set search_path='' as $core$
declare
 timers tstzmultirange; b public.project_activity_buckets; entry_id uuid; cid uuid;
begin
 if p_profile is distinct from p_profile or (select role from public.profiles where id=p_profile and active) is null then raise exception 'Acesso inativo'; end if;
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
end $core$;
revoke all on function private.reconcile_activity_segments_for(uuid,uuid,date[]) from public,anon,authenticated;
create function private.close_activity_months_for(p_profile uuid)
returns jsonb language plpgsql security definer set search_path='' as $core$
declare
 uid uuid:=p_profile;
 cutoff date:=date_trunc('month',now() at time zone 'America/Sao_Paulo')::date;
 month_value date;
 source_detected numeric;
 source_confirmed numeric;
 archived_detected numeric;
 archived_confirmed numeric;
 top_label text;
 top_seconds numeric;
 row_n integer;
 archived_months integer:=0;
 deleted_rows integer:=0;
begin
 if uid is null or (select role from public.profiles where id=p_profile and active) is null then raise exception 'Acesso inativo'; end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text,1));
 for month_value in
  select distinct date_trunc('month',d.day)::date
  from public.activity_daily d
  where d.profile_id=uid and d.day<cutoff
  order by 1
 loop
  if exists(select 1 from public.activity_monthly_summaries s where s.profile_id=uid and s.month_start=month_value) then
   delete from public.activity_daily d where d.profile_id=uid and d.day>=month_value and d.day<(month_value+interval '1 month')::date;
   get diagnostics row_n=row_count;
   deleted_rows:=deleted_rows+row_n;
   continue;
  end if;

  select coalesce(sum(detected_seconds),0),coalesce(sum(confirmed_seconds),0)
   into source_detected,source_confirmed
  from public.activity_daily
  where profile_id=uid and day>=month_value and day<(month_value+interval '1 month')::date;

  insert into public.activity_monthly_summaries(profile_id,month_start,detected_seconds,confirmed_seconds,context_count,top_context_label,top_context_seconds)
  values(uid,month_value,source_detected,source_confirmed,0,'Sem atividade',0);

  insert into public.activity_monthly_contexts(profile_id,month_start,context_key,context_label,app,detected_seconds,confirmed_seconds,first_seen_at,last_seen_at)
  select uid,month_value,context_key,
   (array_agg(coalesce(review_label,context_label) order by last_seen_at desc))[1],
   (array_agg(app order by last_seen_at desc))[1],
   sum(detected_seconds)::numeric(14,3),sum(confirmed_seconds)::numeric(14,3),min(first_seen_at),max(last_seen_at)
  from public.activity_daily
  where profile_id=uid and day>=month_value and day<(month_value+interval '1 month')::date
  group by context_key;

  select coalesce(sum(detected_seconds),0),coalesce(sum(confirmed_seconds),0)
   into archived_detected,archived_confirmed
  from public.activity_monthly_contexts
  where profile_id=uid and month_start=month_value;
  if archived_detected<>source_detected or archived_confirmed<>source_confirmed then
   raise exception 'Falha ao validar o resumo mensal';
  end if;

  select context_label,detected_seconds into top_label,top_seconds
  from public.activity_monthly_contexts
  where profile_id=uid and month_start=month_value
  order by detected_seconds desc,context_label limit 1;

  update public.activity_monthly_summaries set
   detected_seconds=source_detected,confirmed_seconds=source_confirmed,
   context_count=(select count(*) from public.activity_monthly_contexts where profile_id=uid and month_start=month_value),
   top_context_label=coalesce(top_label,'Sem atividade'),top_context_seconds=coalesce(top_seconds,0),closed_at=now()
  where profile_id=uid and month_start=month_value;

  delete from public.activity_daily d where d.profile_id=uid and d.day>=month_value and d.day<(month_value+interval '1 month')::date;
  get diagnostics row_n=row_count;
  deleted_rows:=deleted_rows+row_n;
  archived_months:=archived_months+1;
 end loop;

 delete from public.capture_days c where c.profile_id=uid and c.day<cutoff;
 return jsonb_build_object('archived_months',archived_months,'deleted_daily_rows',deleted_rows);
end $core$;
revoke all on function private.close_activity_months_for(uuid) from public,anon,authenticated;
create or replace function public.ingest_activity_day(p_device uuid,p_day date,p_captured_at timestamptz,p_rows jsonb) returns integer language sql security definer set search_path='' as $$ select private.ingest_activity_day_for(auth.uid(),p_device,p_day,p_captured_at,p_rows) $$;
create or replace function private.ingest_activity_segments_v2(p_device uuid,p_captured_at timestamptz,p_segments jsonb) returns jsonb language sql security definer set search_path='' as $$ select private.ingest_activity_segments_for(auth.uid(),p_device,p_captured_at,p_segments) $$;
create or replace function public.close_completed_activity_months() returns jsonb language sql security definer set search_path='' as $$ select private.close_activity_months_for(auth.uid()) $$;

create table private.device_capture_write_context(transaction_id bigint primary key,profile_id uuid not null,device_id uuid not null);
alter table private.device_capture_write_context enable row level security;
revoke all on private.device_capture_write_context from public,anon,authenticated;
create function private.is_device_bucket_sync(p_new jsonb,p_old jsonb) returns boolean
language sql stable security definer set search_path='' as $$
 select exists(select 1 from private.device_capture_write_context d
 join private.activity_bucket_sync_context c on c.transaction_id=d.transaction_id and c.profile_id=d.profile_id
 join public.project_activity_buckets b on b.id=c.bucket_id and b.profile_id=d.profile_id and b.device_id=d.device_id
 join public.projetos p on p.id=b.projeto_id and p.created_by=d.profile_id
 where d.transaction_id=txid_current() and c.apontamento_id=(p_new->>'id')::uuid and b.apontamento_id=c.apontamento_id
 and (p_new->>'profile_id')::uuid=d.profile_id and (p_new->>'capture_bucket_id')::uuid=b.id
 and (p_new->>'projeto_id')::uuid=b.projeto_id and (p_new->>'data')::date=b.day
 and p_new->>'descricao'=b.review_label and abs((p_new->>'horas_gastas')::numeric-b.accounted_seconds/3600)<0.00000001
 and p_new->>'modo'='manual' and p_new->>'status'='finalizado' and p_new->>'approval_status'='aprovado'
 and (p_new->>'cliente_id')::uuid is not distinct from p.cliente_id
 and (p_old is null or (p_new-array['horas_gastas','descricao','updated_at'])=(p_old-array['horas_gastas','descricao','updated_at'])))
$$;
revoke all on function private.is_device_bucket_sync(jsonb,jsonb) from public;
grant execute on function private.is_device_bucket_sync(jsonb,jsonb) to authenticated;
create or replace function public.checar_acesso_apontamento()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
as $guard$
declare project_client uuid; reviewer boolean; daily public.activity_daily; bucket public.project_activity_buckets;
begin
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
end $guard$;
create function public.ingest_device_activity_day(p_credential uuid,p_secret text,p_day date,p_captured_at timestamptz,p_rows jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare i record; result jsonb;
begin
 select * into i from private.require_capture_device(p_credential,p_secret);
 if i.state<>'active' then return jsonb_build_object('ok',false,'state',i.state);end if;
 insert into private.device_capture_write_context values(txid_current(),i.profile_id,i.device_id);
 result:=to_jsonb(private.ingest_activity_day_for(i.profile_id,i.device_id,p_day,p_captured_at,p_rows));
 delete from private.device_capture_write_context where transaction_id=txid_current();
 return jsonb_build_object('ok',true,'result',result);
end $$;
revoke all on function public.ingest_device_activity_day(uuid,text,date,timestamptz,jsonb) from public;
grant execute on function public.ingest_device_activity_day(uuid,text,date,timestamptz,jsonb) to anon,authenticated;
create function public.ingest_device_activity_segments_v2(p_credential uuid,p_secret text,p_captured_at timestamptz,p_segments jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare i record; result jsonb;
begin
 select * into i from private.require_capture_device(p_credential,p_secret);
 if i.state<>'active' then return jsonb_build_object('ok',false,'state',i.state);end if;
 insert into private.device_capture_write_context values(txid_current(),i.profile_id,i.device_id);
 result:=to_jsonb(private.ingest_activity_segments_for(i.profile_id,i.device_id,p_captured_at,p_segments));
 delete from private.device_capture_write_context where transaction_id=txid_current();
 return jsonb_build_object('ok',true,'result',result);
end $$;
revoke all on function public.ingest_device_activity_segments_v2(uuid,text,timestamptz,jsonb) from public;
grant execute on function public.ingest_device_activity_segments_v2(uuid,text,timestamptz,jsonb) to anon,authenticated;
create function public.close_device_activity_months(p_credential uuid,p_secret text) returns jsonb language plpgsql security definer set search_path='' as $$
declare i record; result jsonb;
begin
 select * into i from private.require_capture_device(p_credential,p_secret);
 if i.state<>'active' then return jsonb_build_object('ok',false,'state',i.state);end if;
 insert into private.device_capture_write_context values(txid_current(),i.profile_id,i.device_id);
 result:=to_jsonb(private.close_activity_months_for(i.profile_id));
 delete from private.device_capture_write_context where transaction_id=txid_current();
 return jsonb_build_object('ok',true,'result',result);
end $$;
revoke all on function public.close_device_activity_months(uuid,text) from public;
grant execute on function public.close_device_activity_months(uuid,text) to anon,authenticated;

commit;
