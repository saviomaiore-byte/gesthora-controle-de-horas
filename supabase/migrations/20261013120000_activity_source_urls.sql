begin;

create table public.activity_daily_urls (
 profile_id uuid not null,
 device_id uuid not null,
 day date not null,
 context_key text not null,
 source_url text not null check(length(source_url) between 1 and 2048),
 active_seconds numeric(14,3) not null check(active_seconds>0 and active_seconds<='86400'),
 updated_at timestamptz not null default now(),
 primary key(profile_id,device_id,day,context_key,source_url),
 foreign key(profile_id,device_id) references public.capture_devices(profile_id,device_id) on delete cascade,
 foreign key(profile_id,day,context_key) references public.activity_daily(profile_id,day,context_key) on delete cascade,
 check(source_url ~ '^https?://[^/?#@]+/[^?#]*$')
);

create table public.activity_segment_urls (
 profile_id uuid not null,
 device_id uuid not null,
 segment_id uuid not null,
 source_url text not null check(length(source_url) between 1 and 2048),
 updated_at timestamptz not null default now(),
 primary key(profile_id,device_id,segment_id),
 foreign key(profile_id,device_id,segment_id)
  references public.activity_capture_segments(profile_id,device_id,segment_id) on delete cascade,
 check(source_url ~ '^https?://[^/?#@]+/[^?#]*$')
);

alter table public.activity_daily_urls enable row level security;
alter table public.activity_segment_urls enable row level security;
revoke all on public.activity_daily_urls,public.activity_segment_urls from public,anon,authenticated;
grant select on public.activity_daily_urls,public.activity_segment_urls to authenticated;
create policy activity_daily_urls_read_own on public.activity_daily_urls for select to authenticated
 using(profile_id=(select auth.uid()) and (select private.current_role()) is not null);
create policy activity_segment_urls_read_own on public.activity_segment_urls for select to authenticated
 using(profile_id=(select auth.uid()) and (select private.current_role()) is not null);

create function private.ingest_activity_daily_urls(p_device uuid,p_day date,p_captured_at timestamptz,p_rows jsonb)
returns integer language plpgsql security definer set search_path='' as $function$
declare uid uuid:=auth.uid(); n integer;
begin
 if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
 if p_device is null or p_day is null or p_captured_at is null or p_rows is null
  or jsonb_typeof(p_rows)<>'array' or jsonb_array_length(p_rows)>5000 or pg_column_size(p_rows)>5242880 then
  raise exception 'Lote de URLs inválido'; end if;
 if not exists(select 1 from public.capture_devices where profile_id=uid and device_id=p_device)
  or not exists(select 1 from public.capture_days where profile_id=uid and day=p_day and captured_at=p_captured_at) then
  raise exception 'A captura-base ainda não foi aceita'; end if;
 if exists(select 1 from jsonb_to_recordset(p_rows) x(minute_start timestamptz,active_seconds numeric,
   context_key text,context_label text,source_url text)
  where minute_start is null or (minute_start at time zone 'America/Sao_Paulo')::date<>p_day
   or active_seconds is null or active_seconds<=0 or active_seconds>60
   or nullif(btrim(context_key),'') is null or length(context_key)>180
   or nullif(btrim(context_label),'') is null or length(context_label)>160
   or source_url is null or length(source_url)>2048
   or source_url !~ '^https?://[^/?#@]+/[^?#]*$') then raise exception 'URL ou linha inválida'; end if;
 if exists(select 1 from jsonb_to_recordset(p_rows) x(minute_start timestamptz,active_seconds numeric)
   group by minute_start having sum(active_seconds)>60.001) then raise exception 'Mais de 60 segundos no mesmo minuto'; end if;
 delete from public.activity_daily_urls where profile_id=uid and device_id=p_device and day=p_day;
 insert into public.activity_daily_urls(profile_id,device_id,day,context_key,source_url,active_seconds)
 select uid,p_device,p_day,private.timer_capture_context_key(context_key,context_label),source_url,
  sum(active_seconds)::numeric(14,3)
 from jsonb_to_recordset(p_rows) x(minute_start timestamptz,active_seconds numeric,
   context_key text,context_label text,source_url text)
 group by private.timer_capture_context_key(context_key,context_label),source_url
 on conflict(profile_id,device_id,day,context_key,source_url) do update set
  active_seconds=excluded.active_seconds,updated_at=now();
 get diagnostics n=row_count; return n;
end $function$;
revoke all on function private.ingest_activity_daily_urls(uuid,date,timestamptz,jsonb) from public,anon,authenticated;
grant execute on function private.ingest_activity_daily_urls(uuid,date,timestamptz,jsonb) to authenticated;
create function public.ingest_activity_daily_urls(p_device uuid,p_day date,p_captured_at timestamptz,p_rows jsonb)
returns integer language sql security invoker set search_path='' as $function$
 select private.ingest_activity_daily_urls(p_device,p_day,p_captured_at,p_rows)
$function$;
revoke all on function public.ingest_activity_daily_urls(uuid,date,timestamptz,jsonb) from public,anon;
grant execute on function public.ingest_activity_daily_urls(uuid,date,timestamptz,jsonb) to authenticated;

create function private.ingest_activity_segment_urls(p_device uuid,p_captured_at timestamptz,p_rows jsonb)
returns integer language plpgsql security definer set search_path='' as $function$
declare uid uuid:=auth.uid(); n integer;
begin
 if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
 if p_device is null or p_captured_at is null or not isfinite(p_captured_at) or p_rows is null
  or jsonb_typeof(p_rows)<>'array' or jsonb_array_length(p_rows)>5000 or pg_column_size(p_rows)>5242880 then
  raise exception 'Lote de URLs segmentado inválido'; end if;
 if p_captured_at>now()+interval '5 minutes' or p_captured_at<now()-interval '1 hour' then
  raise exception 'Coleta expirada'; end if;
 if not exists(select 1 from public.capture_devices where profile_id=uid and device_id=p_device) then
  raise exception 'Computador não vinculado'; end if;
 if exists(select 1 from jsonb_to_recordset(p_rows) x(segment_id uuid,source_url text)
  where segment_id is null or source_url is null or length(source_url)>2048
   or source_url !~ '^https?://[^/?#@]+/[^?#]*$') then raise exception 'URL de segmento inválida'; end if;
 if exists(select 1 from jsonb_to_recordset(p_rows) x(segment_id uuid,source_url text)
  group by segment_id having count(distinct source_url)>1) then raise exception 'URL de segmento ambígua'; end if;
 if exists(select 1 from jsonb_to_recordset(p_rows) x(segment_id uuid,source_url text)
  where not exists(select 1 from public.activity_capture_segments s
   where s.profile_id=uid and s.device_id=p_device and s.segment_id=x.segment_id)) then
  raise exception 'Segmento ainda não foi aceito'; end if;
 insert into public.activity_segment_urls(profile_id,device_id,segment_id,source_url)
 select distinct uid,p_device,segment_id,source_url
 from jsonb_to_recordset(p_rows) x(segment_id uuid,source_url text)
 on conflict(profile_id,device_id,segment_id) do update set source_url=excluded.source_url,updated_at=now();
 get diagnostics n=row_count; return n;
end $function$;
revoke all on function private.ingest_activity_segment_urls(uuid,timestamptz,jsonb) from public,anon,authenticated;
grant execute on function private.ingest_activity_segment_urls(uuid,timestamptz,jsonb) to authenticated;
create function public.ingest_activity_segment_urls(p_device uuid,p_captured_at timestamptz,p_rows jsonb)
returns integer language sql security invoker set search_path='' as $function$
 select private.ingest_activity_segment_urls(p_device,p_captured_at,p_rows)
$function$;
revoke all on function public.ingest_activity_segment_urls(uuid,timestamptz,jsonb) from public,anon;
grant execute on function public.ingest_activity_segment_urls(uuid,timestamptz,jsonb) to authenticated;

commit;
