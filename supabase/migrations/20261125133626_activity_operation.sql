-- Operando ou visualizando: por dispositivo, dia, contexto e tela, quanto do
-- tempo ativo medido teve uso recente de mouse ou teclado. Não altera horas.
create table public.activity_operation_daily(
 profile_id uuid not null references public.profiles(id) on delete cascade,
 device_id uuid not null,
 day date not null,
 context_key text not null check(length(context_key) between 1 and 180),
 source_url text not null default '' check(length(source_url)<=2048),
 measured_seconds numeric(14,3) not null check(measured_seconds>=0 and measured_seconds<=86400),
 operated_seconds numeric(14,3) not null check(operated_seconds>=0 and operated_seconds<=measured_seconds),
 updated_at timestamptz not null default now(),
 primary key(profile_id,device_id,day,context_key,source_url)
);
create index activity_operation_daily_day_idx on public.activity_operation_daily(profile_id,day);
alter table public.activity_operation_daily enable row level security;
revoke all on public.activity_operation_daily from public,anon,authenticated;
grant select on public.activity_operation_daily to authenticated;
create policy activity_operation_daily_own_read on public.activity_operation_daily for select to authenticated
 using (profile_id=(select auth.uid()) and (select private.current_role()) is not null);

create function public.ingest_device_activity_operation(
 p_credential uuid,p_secret text,p_day date,p_captured_at timestamptz,p_rows jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $function$
declare i record; n integer:=0; hoje date:=(now() at time zone 'America/Sao_Paulo')::date;
begin
 select * into i from private.require_capture_device(p_credential,p_secret);
 if i.state<>'active' then return jsonb_build_object('ok',false,'state',i.state); end if;
 if p_day is null or p_day>hoje or p_day<hoje-7 then raise exception 'Data fora dos últimos 7 dias'; end if;
 if p_captured_at is null or p_captured_at>now()+interval '5 minutes' or p_captured_at<now()-interval '1 hour'
  or p_rows is null or jsonb_typeof(p_rows)<>'array' or jsonb_array_length(p_rows) not between 1 and 500
  or pg_column_size(p_rows)>1048576 then raise exception 'Lote de operação inválido'; end if;
 if exists(select 1 from jsonb_to_recordset(p_rows) x(context_key text,context_label text,source_url text,
   measured_seconds numeric,operated_seconds numeric)
  where nullif(btrim(context_key),'') is null or length(context_key)>180 or length(context_label)>160
   or source_url is null or length(source_url)>2048
   or (source_url<>'' and source_url !~ '^https?://[^/?#@]+/[^?#]*$')
   or measured_seconds is null or not (measured_seconds between 0 and 86400)
   or operated_seconds is null or operated_seconds<0 or operated_seconds>measured_seconds) then
  raise exception 'Linha de operação inválida'; end if;
 if (select sum(measured_seconds) from jsonb_to_recordset(p_rows) x(measured_seconds numeric))>86400 then
  raise exception 'Mais de 24 horas no dia'; end if;
 -- Substitui o dia deste dispositivo: linhas que sumiram não ficam para trás.
 delete from public.activity_operation_daily o where o.profile_id=i.profile_id and o.device_id=i.device_id and o.day=p_day;
 insert into public.activity_operation_daily(profile_id,device_id,day,context_key,source_url,measured_seconds,operated_seconds)
 select i.profile_id,i.device_id,p_day,private.timer_capture_context_key(x.context_key,x.context_label),x.source_url,
  sum(x.measured_seconds),sum(x.operated_seconds)
 from jsonb_to_recordset(p_rows) x(context_key text,context_label text,source_url text,measured_seconds numeric,operated_seconds numeric)
 group by 4,5;
 get diagnostics n=row_count;
 return jsonb_build_object('ok',true,'result',n);
end $function$;
revoke all on function public.ingest_device_activity_operation(uuid,text,date,timestamptz,jsonb) from public;
grant execute on function public.ingest_device_activity_operation(uuid,text,date,timestamptz,jsonb) to anon,authenticated;
notify pgrst,'reload schema';
