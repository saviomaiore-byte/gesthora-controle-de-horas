-- Break caught: new evidence/timers must not rewrite unrelated retained days.
begin;
do $test$
declare
 a uuid:=gen_random_uuid(); device uuid:=gen_random_uuid(); p uuid:=gen_random_uuid();
 t timestamptz:=((now() at time zone 'America/Sao_Paulo')::date-1 + time '09:00') at time zone 'America/Sao_Paulo';
 old_row tid; old_bucket tid; old_day date; started timestamptz;
begin
 insert into auth.users(id,raw_user_meta_data) values(a,'{"nome":"Historical volume fixture"}');
 update public.profiles set active=true where id=a;
 perform set_config('request.jwt.claim.sub',a::text,true);
 set local role authenticated;
 insert into public.capture_devices(profile_id,device_id) values(a,device);
 insert into public.projetos(id,nome,status) values(p,'History volume','em_andamento');
 reset role;
 -- 6000 retained exact intervals, 30+ days ago, with already reconciled buckets.
 insert into public.activity_capture_segments(profile_id,device_id,segment_id,raw_start_at,raw_end_at,
  raw_active_seconds,raw_active_intervals,accounted_intervals,accounted_seconds,context_key,context_label,evidence_captured_at)
 select a,device,gen_random_uuid(),x,x+interval '1 second',1,tstzmultirange(tstzrange(x,x+interval '1 second','[)')),
  tstzmultirange(tstzrange(x,x+interval '1 second','[)')),1,'app:history.exe','History',t-interval '30 days'
 from (select t-interval '30 days'-(g/300)*interval '1 day'+(g%300)*interval '2 seconds' as x from generate_series(0,5999) g) h;
 insert into public.project_activity_buckets(profile_id,device_id,day,context_key,review_label,accounted_seconds)
 select a,device,(raw_start_at at time zone 'America/Sao_Paulo')::date,'app:history.exe','History',sum(accounted_seconds)
 from public.activity_capture_segments where profile_id=a group by (raw_start_at at time zone 'America/Sao_Paulo')::date;
 select ctid into old_row from public.activity_capture_segments where profile_id=a order by raw_start_at limit 1;
 select ctid,day into old_bucket,old_day from public.project_activity_buckets where profile_id=a order by day limit 1;
 set local role authenticated;
 started:=clock_timestamp();
 perform public.ingest_activity_segments_v2(device,now(),jsonb_build_array(jsonb_build_object(
  'segment_id',gen_random_uuid(),'start_at',t,'end_at',t+interval '5 minutes','active_seconds',300,
  'context_key','app:current.exe','context_label','Current','project_id',p)));
 insert into public.apontamentos(profile_id,projeto_id,data,descricao,modo,status,hora_inicio,hora_fim,tipo)
 values(a,p,(t at time zone 'America/Sao_Paulo')::date,'Current timer','ponto','finalizado',t,t+interval '1 minute','projeto');
 if not exists(select 1 from public.activity_capture_segments where profile_id=a and ctid=old_row)
  or not exists(select 1 from public.project_activity_buckets where profile_id=a and day=old_day and ctid=old_bucket) then
  raise exception 'FAIL current timer rewrote unrelated historical evidence/buckets'; end if;
 if (select accounted_seconds from public.project_activity_buckets where profile_id=a and context_key='app:current.exe') is distinct from 240 then
  raise exception 'FAIL bounded reconciliation missed current timer'; end if;
 raise notice 'PASS 6000 retained segments: current ingest+timer % ms',extract(epoch from(clock_timestamp()-started))*1000;
 reset role;
end;
$test$;
rollback;
