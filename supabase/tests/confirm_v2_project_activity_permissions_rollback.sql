-- Run as postgres: exercise the public wrapper as an active authenticated
-- account and roll back all fixture data.
begin;
do $test$
declare
 uid uuid:=gen_random_uuid(); device uuid:=gen_random_uuid(); project_id uuid:=gen_random_uuid();
 bucket_id uuid:=gen_random_uuid(); segment_id uuid:=gen_random_uuid(); entry_id uuid;
 d date:=(now() at time zone 'America/Sao_Paulo')::date-1;
 started timestamptz:=(((now() at time zone 'America/Sao_Paulo')::date-1)+time '09:00') at time zone 'America/Sao_Paulo';
begin
 insert into auth.users(id,raw_user_meta_data)
 values(uid,'{"nome":"V2 confirmation permission test"}');
 update public.profiles set active=true where id=uid;
 perform set_config('request.jwt.claim.sub',uid::text,true);
 insert into public.projetos(id,nome,status,created_by)
 values(project_id,'V2 confirmation permission test','em_andamento',uid);
 insert into public.capture_devices(profile_id,device_id) values(uid,device);
 insert into public.activity_capture_segments(profile_id,device_id,segment_id,raw_start_at,raw_end_at,
  raw_active_seconds,raw_active_intervals,accounted_intervals,accounted_seconds,
  context_key,context_label,projeto_id,evidence_captured_at)
 values(uid,device,segment_id,started,started+interval '10 minutes',
  600,
  tstzmultirange(tstzrange(started,started+interval '10 minutes','[)')),
  tstzmultirange(tstzrange(started,started+interval '10 minutes','[)')),600,
  'app:v2-permission-test.exe','V2 permission test',null,started+interval '10 minutes');
 insert into public.project_activity_buckets(id,profile_id,device_id,day,projeto_id,context_key,review_label,accounted_seconds)
 values(bucket_id,uid,device,d,null,'app:v2-permission-test.exe','V2 permission test',600);
 set local role authenticated;
 entry_id:=public.confirm_v2_project_activity(bucket_id,project_id,'V2 permission test');
 if not exists(select 1 from public.apontamentos where id=entry_id and profile_id=uid
  and projeto_id=project_id and descricao='V2 permission test' and approval_status='aprovado'
  and abs(horas_gastas-600.0/3600)<0.00000001) then
  raise exception 'FAIL public RPC did not create the expected official record';
 end if;
end;
$test$;
rollback;
