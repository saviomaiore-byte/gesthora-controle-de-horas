-- Run as postgres: real RLS/RPC/trigger behavior, all fixtures rolled back.
begin;
do $test$
declare
 a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); device uuid:=gen_random_uuid();
 pa uuid:=gen_random_uuid(); pb uuid:=gen_random_uuid(); foreign_project uuid:=gen_random_uuid();
 s0 uuid:=gen_random_uuid(); sa uuid:=gen_random_uuid(); sb uuid:=gen_random_uuid();
 scope_a uuid:=gen_random_uuid(); scope_b uuid:=gen_random_uuid();
 t timestamptz:=((now() at time zone 'America/Sao_Paulo')::date-1 + time '09:00') at time zone 'America/Sao_Paulo';
 sync timestamptz:=now(); batch jsonb; result jsonb; old_entry uuid; timer_id uuid;
 z uuid:=gen_random_uuid(); denied boolean; n integer;
begin
 if to_regprocedure('public.ingest_activity_segments_v2(uuid,timestamp with time zone,jsonb)') is null then
  raise exception 'FAIL segmented capture RPC missing'; end if;
 insert into auth.users(id,raw_user_meta_data) values(a,'{"nome":"Segments A"}'),(b,'{"nome":"Segments B"}');
 update public.profiles set active=true where id in(a,b);
 perform set_config('request.jwt.claim.sub',b::text,true);
 set local role authenticated;
 insert into public.projetos(id,nome,status) values(foreign_project,'Foreign project','em_andamento');
 perform set_config('request.jwt.claim.sub',a::text,true);
 insert into public.capture_devices(profile_id,device_id) values(a,device);
 insert into public.projetos(id,nome,status) values(pa,'A','em_andamento'),(pb,'B','em_andamento');
 batch:=jsonb_build_array(
  jsonb_build_object('segment_id',s0,'start_at',t,'end_at',t+interval '10 minutes','active_seconds',600,'context_key','app:editor.exe','context_label','Editor'),
  jsonb_build_object('segment_id',sa,'start_at',t+interval '10 minutes','end_at',t+interval '25 minutes','active_seconds',900,'context_key','app:editor.exe','context_label','Editor','project_id',pa,'scope_session_id',scope_a),
  jsonb_build_object('segment_id',sb,'start_at',t+interval '25 minutes','end_at',t+interval '40 minutes','active_seconds',900,'context_key','app:editor.exe','context_label','Editor','project_id',pb,'scope_session_id',scope_b));
 result:=public.ingest_activity_segments_v2(device,sync,batch);
 if (result->>'last_accepted_sync')::timestamptz<>sync then raise exception 'FAIL accepted watermark'; end if;
 if (select accounted_seconds from public.project_activity_buckets where profile_id=a and projeto_id is null) is distinct from 600
   or (select accounted_seconds from public.project_activity_buckets where profile_id=a and projeto_id=pa) is distinct from 900
   or (select accounted_seconds from public.project_activity_buckets where profile_id=a and projeto_id=pb) is distinct from 900 then
  raise exception 'FAIL expected 10 minutes outside, 15 in A, 15 in B'; end if;
 if (select count(*) from public.apontamentos where profile_id=a)<>2 then
  raise exception 'FAIL outside-project capture became official or project entries duplicated'; end if;
 select apontamento_id into old_entry from public.project_activity_buckets where profile_id=a and projeto_id=pa;
 perform public.ingest_activity_segments_v2(device,sync,jsonb_build_array(batch->2,batch->0,batch->1));
 perform public.ingest_activity_segments_v2(device,sync+interval '1 second',batch);
 if (select sum(accounted_seconds) from public.project_activity_buckets where profile_id=a) is distinct from 2400
  or (select count(*) from public.activity_capture_segments where profile_id=a)<>3
  or (select count(*) from public.apontamentos where profile_id=a)<>2 then raise exception 'FAIL day replay duplicated totals'; end if;
 denied:=false;
 begin perform public.ingest_activity_segments_v2(device,sync,batch);
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL old batch accepted'; end if;
 denied:=false;
 begin perform public.ingest_activity_segments_v2(device,sync+interval '1 second',jsonb_set(batch,'{1,active_seconds}','800'));
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL equal version can replace newer evidence'; end if;

 -- Late manual timer corrects an already approved official bucket, not raw evidence.
 insert into public.apontamentos(profile_id,projeto_id,data,descricao,modo,status,hora_inicio,hora_fim,tipo)
 values(a,pa,t::date,'Manual overlap','ponto','finalizado',t+interval '15 minutes',t+interval '20 minutes','projeto');
 if (select accounted_seconds from public.project_activity_buckets where profile_id=a and projeto_id=pa) is distinct from 600
  or not exists(select 1 from public.apontamentos where id=old_entry and abs(horas_gastas-600.0/3600)<0.00000001)
  or not exists(select 1 from public.activity_capture_segments where segment_id=sa and raw_active_seconds=900 and accounted_seconds=600) then
  raise exception 'FAIL late timer precedence/evidence/stable official ID'; end if;
 denied:=false;
 begin update public.apontamentos set horas_gastas=horas_gastas+1 where id=old_entry;
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL client edited approved bucket duration'; end if;
 perform set_config('hc.bucket_sync','true',true);
 denied:=false;
 begin update public.apontamentos set horas_gastas=0 where id=old_entry;
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL forged GUC bypassed approved entry guard'; end if;

 -- Computed source cannot be reopened and reclassified, even by its owner/admin.
 reset role;
 update public.profiles set role='admin' where id=a;
 set local role authenticated;
 denied:=false;
 begin update public.apontamentos set approval_status='rascunho' where id=old_entry;
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL admin can reopen and detach computed entry semantics'; end if;
 reset role;
 update public.profiles set role='employee' where id=a;
 set local role authenticated;

 -- Timer finished first; late captured interval still loses its overlap.
 insert into public.apontamentos(profile_id,projeto_id,data,descricao,modo,status,hora_inicio,hora_fim,tipo)
 values(a,pa,t::date,'Earlier finished timer','ponto','finalizado',t+interval '1 hour',t+interval '1 hour 5 minutes','projeto');
 result:=public.ingest_activity_segments_v2(device,sync+interval '2 seconds',jsonb_build_array(jsonb_build_object(
 'segment_id',gen_random_uuid(),'start_at',t+interval '1 hour','end_at',t+interval '1 hour 10 minutes',
 'active_seconds',600,'context_key','app:late.exe','context_label','Late Editor','project_id',pa)));
 if (select accounted_seconds from public.project_activity_buckets where profile_id=a and context_key='app:late.exe') is distinct from 300 then
  raise exception 'FAIL capture received after timer ended'; end if;

 -- Full suppression keeps the same official ID with zero hours; later corrections restore it.
 perform public.ingest_activity_segments_v2(device,sync+interval '3 seconds',jsonb_build_array(jsonb_build_object(
 'segment_id',z,'start_at',t+interval '2 hours','end_at',t+interval '2 hours 10 minutes',
 'active_seconds',600,'context_key','app:zero.exe','context_label','Zero Editor','project_id',pa)));
 select apontamento_id into old_entry from public.project_activity_buckets where profile_id=a and context_key='app:zero.exe';
 insert into public.apontamentos(profile_id,projeto_id,data,descricao,modo,status,hora_inicio,hora_fim,tipo)
 values(a,pa,t::date,'Full overlap','ponto','finalizado',t+interval '2 hours',t+interval '2 hours 10 minutes','projeto') returning id into timer_id;
 if not exists(select 1 from public.apontamentos where id=old_entry and horas_gastas=0)
  or not exists(select 1 from public.activity_capture_segments where segment_id=z and raw_active_seconds=600 and accounted_seconds=0) then
  raise exception 'FAIL full timer overlap loses ID/evidence or keeps duplicate time'; end if;
 update public.apontamentos set hora_fim=t+interval '2 hours 5 minutes' where id=timer_id;
 if not exists(select 1 from public.apontamentos where id=old_entry and abs(horas_gastas-300.0/3600)<0.00000001) then
  raise exception 'FAIL timer correction did not restore capture'; end if;

 -- In-progress timer blocks capture immediately; stopping restores uncovered tail.
 insert into public.apontamentos(profile_id,projeto_id,data,descricao,modo,status,hora_inicio,tipo)
 values(a,null,t::date,'Running timer','ponto','em_andamento',t+interval '3 hours','interno') returning id into timer_id;
 perform public.ingest_activity_segments_v2(device,sync+interval '4 seconds',jsonb_build_array(jsonb_build_object(
 'segment_id',gen_random_uuid(),'start_at',t+interval '3 hours','end_at',t+interval '3 hours 5 minutes',
 'active_seconds',300,'context_key','app:running.exe','context_label','Running Editor','project_id',pa)));
 if (select accounted_seconds from public.project_activity_buckets where profile_id=a and context_key='app:running.exe') is distinct from 0 then
  raise exception 'FAIL running timer did not suppress capture'; end if;
 update public.apontamentos set status='finalizado',hora_fim=t+interval '3 hours 2 minutes' where id=timer_id;
 if (select accounted_seconds from public.project_activity_buckets where profile_id=a and context_key='app:running.exe') is distinct from 180 then
  raise exception 'FAIL stopped timer tail'; end if;

 -- Partial activity must retain exact active intervals, not assume evenly spread activity.
 perform public.ingest_activity_segments_v2(device,sync+interval '5 seconds',jsonb_build_array(
 jsonb_build_object('segment_id',gen_random_uuid(),'start_at',t+interval '4 hours','end_at',t+interval '4 hours 3 minutes',
 'active_seconds',120,'active_intervals',jsonb_build_array(
  jsonb_build_object('start_at',t+interval '4 hours','end_at',t+interval '4 hours 1 minute'),
  jsonb_build_object('start_at',t+interval '4 hours 2 minutes','end_at',t+interval '4 hours 3 minutes')),
 'context_key','app:idle.exe','context_label','Idle Editor','project_id',pa),
 jsonb_build_object('segment_id',gen_random_uuid(),'start_at',t+interval '4 hours 3 minutes','end_at',t+interval '4 hours 5 minutes',
 'active_seconds',0,'context_key','app:idle.exe','context_label','Idle Editor','project_id',pa)));
 if (select accounted_seconds from public.project_activity_buckets where profile_id=a and context_key='app:idle.exe') is distinct from 120 then
  raise exception 'FAIL pause/inactivity'; end if;

 -- Same minute, same app, two projects: exact half-open intervals.
 perform public.ingest_activity_segments_v2(device,sync+interval '6 seconds',jsonb_build_array(
 jsonb_build_object('segment_id',gen_random_uuid(),'start_at',t+interval '5 hours','end_at',t+interval '5 hours 30 seconds','active_seconds',30,'context_key','app:switch.exe','context_label','Switch Editor','project_id',pa),
 jsonb_build_object('segment_id',gen_random_uuid(),'start_at',t+interval '5 hours 30 seconds','end_at',t+interval '5 hours 1 minute','active_seconds',30,'context_key','app:switch.exe','context_label','Switch Editor','project_id',pb)));
 if (select sum(accounted_seconds) from public.project_activity_buckets where profile_id=a and context_key='app:switch.exe') is distinct from 60
  or (select count(*) from public.project_activity_buckets where profile_id=a and context_key='app:switch.exe' and accounted_seconds=30)<>2 then
  raise exception 'FAIL project switch inside a minute'; end if;
 denied:=false;
 begin perform public.ingest_activity_segments_v2(device,sync+interval '7 seconds',jsonb_build_array(jsonb_build_object(
 'segment_id',gen_random_uuid(),'start_at',t+interval '5 hours 15 seconds','end_at',t+interval '5 hours 45 seconds',
 'active_seconds',30,'context_key','app:overlap.exe','context_label','Overlap')));
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL cross-context overlap accepted'; end if;
 denied:=false;
 begin perform public.ingest_activity_segments_v2(device,sync+interval '7 seconds',jsonb_build_array(jsonb_set(batch->1,'{project_id}',to_jsonb(foreign_project))));
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL foreign project accepted'; end if;
 denied:=false;
 begin perform public.ingest_activity_segments_v2(gen_random_uuid(),sync+interval '7 seconds','[]');
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL unauthorized device accepted'; end if;
 denied:=false;
 begin perform public.ingest_activity_segments_v2(device,sync+interval '7 seconds',jsonb_build_array(batch->0,batch->0));
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL duplicate identity in batch accepted'; end if;
 denied:=false;
 begin perform public.ingest_activity_segments_v2(device,sync+interval '7 seconds',jsonb_build_array(jsonb_set(batch->0,'{active_seconds}','601')));
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL active seconds exceed raw duration'; end if;
 denied:=false;
 begin perform public.ingest_activity_day(device,(t at time zone 'America/Sao_Paulo')::date,sync,'[]');
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL mixed v1/v2 day accepted'; end if;
 denied:=false;
 begin update public.activity_capture_segments set raw_active_seconds=1 where profile_id=a;
 exception when insufficient_privilege then denied:=true; end;
 if not denied then raise exception 'FAIL client can forge evidence'; end if;
 if (select last_accepted_sync from public.activity_segment_sync_state where profile_id=a) is distinct from sync+interval '6 seconds' then
  raise exception 'FAIL invalid batch moved watermark'; end if;
 -- Completion/archive must not invalidate accepted or delayed historical evidence.
 update public.projetos set status='concluido',archived_at=now() where id=pa;
 perform public.ingest_activity_segments_v2(device,sync+interval '7 seconds',batch);
 perform public.ingest_activity_segments_v2(device,sync+interval '8 seconds',jsonb_build_array(jsonb_build_object(
 'segment_id',gen_random_uuid(),'start_at',t+interval '6 hours','end_at',t+interval '6 hours 1 minute',
 'active_seconds',60,'context_key','app:historical.exe','context_label','Historical Editor','project_id',pa)));
 if (select accounted_seconds from public.project_activity_buckets where profile_id=a and context_key='app:historical.exe') is distinct from 60 then
  raise exception 'FAIL delayed historical project capture after completion'; end if;
 denied:=false;
 begin perform public.ingest_activity_segments_v2(device,now()+interval '20 seconds',jsonb_build_array(jsonb_build_object(
 'segment_id',gen_random_uuid(),'start_at',now()+interval '1 second','end_at',now()+interval '2 seconds',
 'active_seconds',1,'context_key','app:closed.exe','context_label','Closed Editor','project_id',pa)));
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL post-completion project capture accepted'; end if;
 perform set_config('request.jwt.claim.sub',b::text,true);
 if exists(select 1 from public.activity_capture_segments where profile_id=a)
  or exists(select 1 from public.project_activity_buckets where profile_id=a) then raise exception 'FAIL RLS isolation'; end if;
 reset role;
 update public.profiles set active=false where id=a;
 perform set_config('request.jwt.claim.sub',a::text,true);
 set local role authenticated;
 denied:=false;
 begin perform public.ingest_activity_segments_v2(device,sync+interval '7 seconds','[]');
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL inactive capture accepted'; end if;
 reset role;
 set local role anon;
 denied:=false;
 begin perform public.ingest_activity_segments_v2(device,sync+interval '7 seconds','[]');
 exception when insufficient_privilege then denied:=true; end;
 if not denied then raise exception 'FAIL anonymous RPC allowed'; end if;
 reset role;
end;
$test$;
rollback;
