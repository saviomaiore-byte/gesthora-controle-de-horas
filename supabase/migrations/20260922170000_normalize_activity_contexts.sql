begin;

create or replace function public.ingest_activity_day(p_device uuid,p_day date,p_captured_at timestamptz,p_rows jsonb)
returns integer language plpgsql security definer set search_path='' as $$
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
end $$;
revoke all on function public.ingest_activity_day(uuid,date,timestamptz,jsonb) from public,anon;
grant execute on function public.ingest_activity_day(uuid,date,timestamptz,jsonb) to authenticated;

with mapped as (
 select d.*,
  case
   when context_key='site:localhost' and context_label ~* 'hour[ -]?counter' then 'project:hour-counter'
   when context_key='site:preview--logistica-pactum.lovable.app' then 'project:pactum'
   when context_key='site:claude.ai' then 'app:claude.exe'
   when context_key='site:cursor.com' then 'app:cursor.exe'
   when context_key in ('site:chatgpt.com','site:openai.com') then 'app:chatgpt.exe'
   else context_key end as target_key
 from public.activity_daily d
 where confirmed_seconds=0 and apontamento_id is null
), keep_rows as (
 select * from mapped
 where not (
  context_key in ('app:applicationframehost.exe','app:chatgptinstaller.exe','app:searchhost.exe',
   'app:startmenuexperiencehost.exe','app:shellhost.exe','app:shellexperiencehost.exe',
   'app:pickerhost.exe','app:openwith.exe','app:unknown')
  or context_key ~ '^app:.*setup.*\.tmp$'
  or context_key in ('site:bing.com','site:www.bing.com','site:google.com','site:www.google.com',
   'site:duckduckgo.com','site:search.yahoo.com')
  or context_label ~* '\m(pesquisar|login)\M'
 )
), aggregated as (
 select profile_id,day,target_key,
  (array_agg(context_label order by last_seen_at desc))[1] as context_label,
  (array_agg(app order by last_seen_at desc))[1] as app,
  (array_agg(project_hint order by last_seen_at desc))[1] as project_hint,
  sum(detected_seconds)::numeric(12,3) as detected_seconds,
  min(first_seen_at) as first_seen_at,max(last_seen_at) as last_seen_at
 from keep_rows group by profile_id,day,target_key
), removed as (
 delete from public.activity_daily d using mapped m
 where d.profile_id=m.profile_id and d.day=m.day and d.context_key=m.context_key
 returning d.profile_id
)
insert into public.activity_daily(profile_id,day,context_key,context_label,app,project_hint,
 detected_seconds,confirmed_seconds,first_seen_at,last_seen_at)
select profile_id,day,target_key,context_label,app,project_hint,detected_seconds,0,first_seen_at,last_seen_at
from aggregated
on conflict(profile_id,day,context_key) do update set
 context_label=excluded.context_label,app=excluded.app,project_hint=excluded.project_hint,
 detected_seconds=public.activity_daily.detected_seconds+excluded.detected_seconds,
 first_seen_at=least(public.activity_daily.first_seen_at,excluded.first_seen_at),
 last_seen_at=greatest(public.activity_daily.last_seen_at,excluded.last_seen_at),updated_at=now();

commit;
