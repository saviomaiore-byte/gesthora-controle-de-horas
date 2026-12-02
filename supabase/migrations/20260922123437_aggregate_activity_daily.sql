begin;
create table public.activity_daily (
 profile_id uuid not null references public.profiles(id) on delete cascade,
 day date not null,
 context_key text not null,
 context_label text not null,
 review_label text,
 app text not null,
 project_hint text not null,
 detected_seconds numeric(12,3) not null check(detected_seconds>=0),
 confirmed_seconds numeric(12,3) not null default 0 check(confirmed_seconds>=0 and confirmed_seconds<=detected_seconds),
 first_seen_at timestamptz not null,
 last_seen_at timestamptz not null,
 updated_at timestamptz not null default now(),
 primary key(profile_id,day,context_key)
);
alter table public.activity_daily enable row level security;
revoke all on public.activity_daily from public,anon,authenticated;
grant select on public.activity_daily to authenticated;
create policy own_activity_daily_read on public.activity_daily for select to authenticated
 using(profile_id=(select auth.uid()) and (select private.current_role()) is not null);
with normalized as (
 select profile_id,(minute_start at time zone 'America/Sao_Paulo')::date as day,
 regexp_replace(context_key,'^(site:[a-z0-9.-]+):[0-9a-f]{16}$','\1') as stable_key,
 context_label,app,project_hint,minute_start,active_seconds,state
 from public.activity_suggestions
), aggregate_rows as (
 select profile_id,day,stable_key,
 (array_agg(context_label order by minute_start desc))[1] as context_label,
 (array_agg(app order by minute_start desc))[1] as app,
 (array_agg(project_hint order by minute_start desc))[1] as project_hint,
 sum(active_seconds)::numeric(12,3) as detected_seconds,
 coalesce(sum(active_seconds) filter(where state='confirmado'),0)::numeric(12,3) as confirmed_seconds,
 min(minute_start) as first_seen_at,max(minute_start) as last_seen_at
 from normalized group by profile_id,day,stable_key
)
insert into public.activity_daily(profile_id,day,context_key,context_label,app,project_hint,detected_seconds,confirmed_seconds,first_seen_at,last_seen_at)
select profile_id,day,stable_key,context_label,app,project_hint,detected_seconds,confirmed_seconds,first_seen_at,last_seen_at from aggregate_rows;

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

 with normalized as (
  select r.minute_start,r.active_seconds,r.context_label,r.app,r.project_hint,
   regexp_replace(r.context_key,'^(site:[a-z0-9.-]+):[0-9a-f]{16}$','\1') as stable_key
  from jsonb_to_recordset(p_rows) as r(minute_start timestamptz,active_seconds numeric,context_key text,context_label text,app text,project_hint text)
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

create function public.confirm_daily_activity(p_day date,p_context_key text,p_title text,p_projeto_id uuid default null)
returns uuid language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); activity public.activity_daily; clean_title text:=nullif(btrim(p_title),''); project_client uuid; entry_id uuid; delta_seconds numeric;
begin
 if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
 if p_day is null or p_context_key is null or clean_title is null or length(clean_title)>160 then raise exception 'Título inválido'; end if;
 select * into activity from public.activity_daily where profile_id=uid and day=p_day and context_key=p_context_key for update;
 if not found then raise exception 'Registro diário não encontrado'; end if;
 delta_seconds:=activity.detected_seconds-activity.confirmed_seconds;
 if delta_seconds<=0 then raise exception 'Não há tempo novo para confirmar'; end if;
 if p_projeto_id is not null then
  if not private.can_read_project(p_projeto_id) then raise exception 'Projeto sem acesso'; end if;
  select cliente_id into project_client from public.projetos where id=p_projeto_id and status='em_andamento';
  if project_client is null then raise exception 'Projeto indisponível'; end if;
 end if;
 insert into public.apontamentos(profile_id,cliente_id,projeto_id,data,descricao,horas_gastas,modo,status,approval_status,tipo)
 values(uid,project_client,p_projeto_id,p_day,clean_title,delta_seconds/3600,'manual','finalizado','aprovado',
  case when p_projeto_id is null then 'interno' else 'projeto' end)
 returning id into entry_id;
 update public.activity_daily set confirmed_seconds=detected_seconds,review_label=clean_title,updated_at=now()
 where profile_id=uid and day=p_day and context_key=p_context_key;
 return entry_id;
end $$;
revoke all on function public.confirm_daily_activity(date,text,text,uuid) from public,anon;
grant execute on function public.confirm_daily_activity(date,text,text,uuid) to authenticated;
commit;
