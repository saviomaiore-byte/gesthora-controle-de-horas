begin;
do $test$
declare
 a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); p uuid:=gen_random_uuid(); d uuid:=gen_random_uuid();
 e uuid; other uuid; sid uuid; result jsonb; again jsonb; total numeric; denied boolean;
 started timestamptz:=((now() at time zone 'America/Sao_Paulo')::date-1 + time '23:59:37.123456') at time zone 'America/Sao_Paulo';
 ended timestamptz; mid timestamptz; batch jsonb; capture uuid:=gen_random_uuid(); outside uuid:=gen_random_uuid();
 legacy_day date:=(now() at time zone 'America/Sao_Paulo')::date-2; legacy_time timestamptz;
begin
 if to_regprocedure('public.stop_project_timer(uuid)') is null then raise exception 'FAIL project timer RPC missing'; end if;
 insert into auth.users(id,raw_user_meta_data) values(a,'{"nome":"Timer A"}'),(b,'{"nome":"Timer B"}');
 update public.profiles set active=true where id in(a,b);
 perform set_config('request.jwt.claim.sub',a::text,true); set local role authenticated;
 insert into public.capture_devices(profile_id,device_id) values(a,d);
 insert into public.projetos(id,nome,status) values(p,'Timer project','em_andamento');
 insert into public.apontamentos(profile_id,projeto_id,descricao,modo,status,hora_inicio)
 values(a,p,'Across midnight','ponto','em_andamento',started) returning id,timer_session_id into e,sid;
 if sid is null then raise exception 'FAIL start did not create a session'; end if;
 denied:=false;
 begin insert into public.apontamentos(profile_id,projeto_id,descricao,modo,status,hora_inicio)
  values(a,p,'Duplicate start','ponto','em_andamento',now());
 exception when unique_violation then denied:=true; end;
 if not denied or (select count(*) from public.project_timer_sessions where profile_id=a)<>1 then raise exception 'FAIL double start/session leaked'; end if;
 denied:=false; begin update public.projetos set status='concluido' where id=p;
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL concluded running timer'; end if;
 denied:=false; begin update public.projetos set archived_at=now() where id=p;
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL archived running timer'; end if;
 denied:=false; begin update public.apontamentos set status='finalizado',hora_fim=now() where id=e;
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL direct update bypasses split/receipt'; end if;
 perform set_config('request.jwt.claim.sub',b::text,true);
 if exists(select 1 from public.project_timer_sessions where id=sid) then raise exception 'FAIL another owner reads session'; end if;
 denied:=false; begin perform public.stop_project_timer(e);
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL other owner stopped timer'; end if;
 perform set_config('request.jwt.claim.sub',a::text,true);

 -- Capture before stop: the running timer masks both project and general time.
 batch:=jsonb_build_array(
 jsonb_build_object('segment_id',capture,'start_at',started,'end_at',started+interval '10 seconds','active_seconds',10,'context_key','app:editor.exe','context_label','Editor','project_id',p),
 jsonb_build_object('segment_id',outside,'start_at',started+interval '10 seconds','end_at',started+interval '20 seconds','active_seconds',10,'context_key','app:editor.exe','context_label','Editor'));
 perform public.ingest_activity_segments_v2(d,now(),batch);
 if (select sum(accounted_seconds) from public.project_activity_buckets where profile_id=a) is distinct from 0 then raise exception 'FAIL live timer doubled capture'; end if;
 if exists(select 1 from public.project_activity_review where profile_id=a) then raise exception 'FAIL masked capture suggested for review'; end if;
 result:=public.stop_project_timer(e); again:=public.stop_project_timer(e);
 if result is distinct from again then raise exception 'FAIL retry did not return saved receipt'; end if;
 ended:=(result->>'stopped_at')::timestamptz;
 if (result->>'timer_session_id')::uuid is distinct from sid then raise exception 'FAIL session changed at stop'; end if;
 if jsonb_array_length(result->'entry_ids')<>2 then raise exception 'FAIL midnight split not exactly two dates'; end if;
 select sum(timer_seconds) into total from public.apontamentos where timer_session_id=sid;
 if total is distinct from extract(epoch from(ended-started)) or total is distinct from (result->>'total_seconds')::numeric then raise exception 'FAIL seconds lost/duplicated'; end if;
 mid:=((started at time zone 'America/Sao_Paulo')::date+1)::timestamp at time zone 'America/Sao_Paulo';
 if not exists(select 1 from public.apontamentos where id=e and hora_inicio=started and hora_fim=mid and timer_seconds=22.876544)
  or not exists(select 1 from public.apontamentos where timer_session_id=sid and id<>e and hora_inicio=mid and hora_fim=ended) then raise exception 'FAIL boundaries/fractional seconds'; end if;
 if exists(select 1 from public.apontamentos where timer_session_id=sid and data<>(hora_inicio at time zone 'America/Sao_Paulo')::date)
  or (select count(*) from public.apontamentos where timer_session_id=sid)<>2 then raise exception 'FAIL day/idempotent count'; end if;
 -- Compatibility API remains a row, delegates project stop, and is repeatable.
 if (public.finalizar_apontamento(e)).id is distinct from e then raise exception 'FAIL old finalization signature'; end if;
 denied:=false; begin delete from public.apontamentos where id=e;
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL receipt part deleted'; end if;
 denied:=false; begin update public.apontamentos set hora_inicio=hora_inicio+interval '1 second' where id=e;
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL saved interval changed'; end if;
 denied:=false; begin update public.project_timer_sessions set result='{}' where id=sid;
 exception when insufficient_privilege then denied:=true; end;
 if not denied then raise exception 'FAIL client forged receipt'; end if;
 -- Offline evidence arriving after stop still sees both daily timer pieces.
 batch:=batch||jsonb_build_array(jsonb_build_object('segment_id',gen_random_uuid(),
  'start_at',started+interval '20 seconds','end_at',started+interval '40 seconds','active_seconds',20,
  'context_key','app:editor.exe','context_label','Editor','project_id',p));
 perform public.ingest_activity_segments_v2(d,now()+interval '1 second',batch);
 if (select sum(accounted_seconds) from public.project_activity_buckets where profile_id=a) is distinct from 0
  or (select sum(raw_active_seconds) from public.activity_capture_segments where profile_id=a) is distinct from 40
  or exists(select 1 from public.apontamentos where profile_id=a and capture_bucket_id is not null)
  or exists(select 1 from public.project_activity_review where profile_id=a) then raise exception 'FAIL delayed capture/manual precedence'; end if;
 -- Project can close once its timer is stopped.
 update public.projetos set status='concluido',archived_at=now() where id=p;
 denied:=false; begin insert into public.apontamentos(profile_id,projeto_id,descricao,modo,status,hora_inicio)
 values(a,p,'Closed start','ponto','em_andamento',now());
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL started on closed project'; end if;

 -- Non-project legacy timers retain the current flow and no new session.
 insert into public.apontamentos(profile_id,tipo,descricao,modo,status,hora_inicio)
 values(a,'interno','Old standalone timer','ponto','em_andamento',now()-interval '1 minute') returning id into other;
 if (public.finalizar_apontamento(other)).timer_session_id is not null then raise exception 'FAIL legacy timer assigned project session'; end if;
 -- V1 and old minute suggestions also exclude timer-covered offline minutes.
 legacy_time:=(legacy_day+time '10:00') at time zone 'America/Sao_Paulo';
 insert into public.apontamentos(profile_id,tipo,descricao,modo,status,hora_inicio,hora_fim,data)
 values(a,'interno','Old manual interval','ponto','finalizado',legacy_time,legacy_time+interval '30 seconds',legacy_day);
 perform public.ingest_activity_day(d,legacy_day,now(),jsonb_build_array(
  jsonb_build_object('minute_start',legacy_time,'active_seconds',60,'context_key','app:editor.exe','context_label','Editor','app','Editor','project_hint','A classificar'),
  jsonb_build_object('minute_start',legacy_time+interval '1 minute','active_seconds',60,'context_key','app:editor.exe','context_label','Editor','app','Editor','project_hint','A classificar')));
 if (select detected_seconds from public.activity_daily where profile_id=a and day=legacy_day) is distinct from 60 then raise exception 'FAIL V1 timer overlap became pending'; end if;
 reset role;
 insert into public.activity_suggestions(profile_id,device_id,minute_start,context_key,context_label,active_seconds,project_hint,app,classification)
 values(a,d,legacy_time,'app:editor.exe','Editor',60,'A classificar','Outros','a_classificar');
 set local role authenticated;
 if exists(select 1 from public.activity_suggestions where profile_id=a and minute_start=legacy_time) then raise exception 'FAIL old suggestion overlaps timer'; end if;
 -- No anonymous entry point, no direct receipt writes or private capability.
 if has_function_privilege('anon','public.stop_project_timer(uuid)','EXECUTE')
  or has_table_privilege('authenticated','public.project_timer_sessions','INSERT')
  or has_table_privilege('authenticated','private.project_timer_write_context','INSERT') then raise exception 'FAIL public timer permissions'; end if;
end $test$;
rollback;
