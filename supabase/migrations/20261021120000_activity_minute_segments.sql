begin;

-- ingest_activity_day_core_for soma os minutos recebidos e descarta o
-- detalhe — activity_daily guarda só min(minute_start)/max(minute_start)
-- por contexto/dia. Isso faz a fila de revisão mostrar uma faixa só (ex.:
-- "08:11–17:49") mesmo quando a pessoa trocou de app o dia inteiro,
-- sobrepondo visualmente contextos que nunca aconteceram ao mesmo tempo de
-- verdade. Esta tabela guarda o detalhe minuto a minuto (já com o desconto
-- de cronômetro aplicado, pra bater com o total de activity_daily), pra
-- tela de revisão montar blocos contínuos reais — mesma lógica que já
-- existe pro V2 (buildEvidenceBlocks), só que alimentada por esta tabela
-- em vez de activity_capture_segments.
create table public.activity_minute_segments(
 profile_id uuid not null references public.profiles(id) on delete cascade,
 device_id uuid not null,
 context_key text not null,
 raw_start_at timestamptz not null,
 raw_end_at timestamptz not null check(raw_end_at>raw_start_at),
 accounted_seconds numeric(6,3) not null check(accounted_seconds>0 and accounted_seconds<=60),
 created_at timestamptz not null default now(),
 primary key(profile_id,context_key,raw_start_at)
);
create index activity_minute_segments_profile_time_idx on public.activity_minute_segments(profile_id,raw_start_at);
alter table public.activity_minute_segments enable row level security;
create policy activity_minute_segments_read_own on public.activity_minute_segments
 for select using(profile_id=(select auth.uid()) and (select private.current_role()) is not null);
revoke all on public.activity_minute_segments from public,anon,authenticated;
grant select on public.activity_minute_segments to authenticated;

-- CREATE OR REPLACE preserva a assinatura (mesmos 5 parâmetros) — grants
-- existentes continuam valendo, sem precisar revoke/grant de novo.
create or replace function private.ingest_activity_day_core_for(
 p_profile uuid,p_device uuid,p_day date,p_captured_at timestamptz,p_rows jsonb
) returns integer
language plpgsql security definer set search_path='' as $function$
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
 ), daily_insert as (
  insert into public.activity_daily(profile_id,day,context_key,context_label,app,project_hint,detected_seconds,first_seen_at,last_seen_at)
  select uid,p_day,stable_key,context_label,app,project_hint,detected_seconds,first_seen_at,last_seen_at from aggregate_rows
  on conflict(profile_id,day,context_key) do update set
   context_label=excluded.context_label,app=excluded.app,project_hint=excluded.project_hint,
   detected_seconds=greatest(excluded.detected_seconds,public.activity_daily.confirmed_seconds),
   first_seen_at=excluded.first_seen_at,last_seen_at=excluded.last_seen_at,updated_at=now()
  returning 1
 ), segment_insert as (
  insert into public.activity_minute_segments(profile_id,device_id,context_key,raw_start_at,raw_end_at,accounted_seconds)
  select uid,p_device,stable_key,minute_start,minute_start+interval '1 minute',active_seconds
  from unsuppressed where active_seconds>0
  on conflict(profile_id,context_key,raw_start_at) do update set
   device_id=excluded.device_id,raw_end_at=excluded.raw_end_at,accounted_seconds=excluded.accounted_seconds
  returning 1
 )
 select count(*) into n from daily_insert;

 insert into public.capture_days(profile_id,day,captured_at) values(uid,p_day,p_captured_at)
 on conflict(profile_id,day) do update set captured_at=excluded.captured_at;
 return n;
end
$function$;

notify pgrst,'reload schema';
commit;
