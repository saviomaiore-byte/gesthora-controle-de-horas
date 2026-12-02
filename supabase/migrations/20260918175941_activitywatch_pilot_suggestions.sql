-- Pilot: suggested time only. No writes to apontamentos or existing reports.
create table public.capture_devices (
 profile_id uuid primary key references public.profiles(id) on delete cascade,
 device_id uuid not null,
 created_at timestamptz not null default now(),
 unique(profile_id,device_id)
);
create table public.capture_days (
 profile_id uuid not null references public.profiles(id) on delete cascade,
 day date not null,
 captured_at timestamptz not null,
 primary key(profile_id,day)
);
create table public.activity_suggestions (
 profile_id uuid not null,
 device_id uuid not null,
 minute_start timestamptz not null,
 active_seconds numeric not null check(active_seconds>0 and active_seconds<=60),
 company text not null default 'Empresa' check(company='Empresa'),
 project_hint text not null check(project_hint in ('Pactum Logista Hub','Hour Counter','A classificar')),
 app text not null check(app in ('Edge','Chrome','Firefox','ChatGPT','Claude','Cursor','Outros','Vários')),
 classification text not null check(classification in ('vinculo_conhecido','a_classificar')),
 state text not null default 'sugerido' check(state='sugerido'),
 primary key(profile_id,minute_start),
 foreign key(profile_id,device_id) references public.capture_devices(profile_id,device_id),
 check(extract(second from minute_start)=0),
 check((project_hint='A classificar')=(classification='a_classificar'))
);
alter table public.capture_devices enable row level security;
alter table public.capture_days enable row level security;
alter table public.activity_suggestions enable row level security;
revoke all on public.capture_devices,public.capture_days,public.activity_suggestions from public,anon,authenticated;
grant select,insert on public.capture_devices to authenticated;
grant select,insert,update on public.capture_days to authenticated;
grant select,insert,delete on public.activity_suggestions to authenticated;
create policy own_device_read on public.capture_devices for select to authenticated using(profile_id=(select auth.uid()) and (select private.current_role()) is not null);
create policy own_device_insert on public.capture_devices for insert to authenticated with check(profile_id=(select auth.uid()) and (select private.current_role()) is not null);
create policy own_days on public.capture_days for all to authenticated using(profile_id=(select auth.uid()) and (select private.current_role()) is not null) with check(profile_id=(select auth.uid()) and (select private.current_role()) is not null);
create policy own_suggestions_read on public.activity_suggestions for select to authenticated using(profile_id=(select auth.uid()) and (select private.current_role()) is not null);
create policy own_suggestions_insert on public.activity_suggestions for insert to authenticated with check(profile_id=(select auth.uid()) and (select private.current_role()) is not null);
create policy own_suggestions_delete on public.activity_suggestions for delete to authenticated using(profile_id=(select auth.uid()) and (select private.current_role()) is not null);

create function public.ingest_activity_day(p_device uuid,p_day date,p_captured_at timestamptz,p_rows jsonb)
returns integer language plpgsql security invoker set search_path='' as $$
declare uid uuid:=auth.uid(); n integer; row_data record;
begin
 if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
 if p_device is null or p_day is null or p_captured_at is null or p_rows is null then raise exception 'Parâmetros obrigatórios'; end if;
 if p_day>(now() at time zone 'UTC')::date or p_day<(now() at time zone 'UTC')::date-7 then raise exception 'Data fora do piloto (últimos 7 dias UTC)'; end if;
 if p_captured_at>now()+interval '5 minutes' or p_captured_at<now()-interval '1 hour' then raise exception 'Coleta expirada; execute novamente'; end if;
 if jsonb_typeof(p_rows)<>'array' or jsonb_array_length(p_rows)>1440 then raise exception 'Lote inválido'; end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
 insert into public.capture_devices(profile_id,device_id) values(uid,p_device) on conflict(profile_id) do nothing;
 if not exists(select 1 from public.capture_devices where profile_id=uid and device_id=p_device) then raise exception 'Piloto limitado a um computador por usuário'; end if;
 if exists(select 1 from public.capture_days where profile_id=uid and day=p_day and captured_at>p_captured_at) then raise exception 'Coleta mais recente já recebida'; end if;
 for row_data in select * from jsonb_to_recordset(p_rows) as r(minute_start timestamptz,active_seconds numeric,project_hint text,app text,classification text)
 loop
  if row_data.minute_start is null or (row_data.minute_start at time zone 'UTC')::date<>p_day or row_data.minute_start>p_captured_at then raise exception 'Horário fora do lote'; end if;
 end loop;
 delete from public.activity_suggestions where profile_id=uid and minute_start>=p_day::timestamp at time zone 'UTC' and minute_start<(p_day+1)::timestamp at time zone 'UTC';
 insert into public.activity_suggestions(profile_id,device_id,minute_start,active_seconds,project_hint,app,classification)
 select uid,p_device,minute_start,active_seconds,project_hint,app,classification from jsonb_to_recordset(p_rows) as r(minute_start timestamptz,active_seconds numeric,project_hint text,app text,classification text);
 get diagnostics n=row_count;
 insert into public.capture_days(profile_id,day,captured_at) values(uid,p_day,p_captured_at)
 on conflict(profile_id,day) do update set captured_at=excluded.captured_at;
 return n;
end $$;
revoke all on function public.ingest_activity_day(uuid,date,timestamptz,jsonb) from public,anon;
grant execute on function public.ingest_activity_day(uuid,date,timestamptz,jsonb) to authenticated;
