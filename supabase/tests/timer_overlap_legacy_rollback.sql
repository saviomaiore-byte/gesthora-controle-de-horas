begin;
do $test$
declare
 a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); p uuid:=gen_random_uuid();
 e uuid; sid uuid; c uuid; full_entry uuid; suggestion_entry uuid; failing uuid;
 t timestamptz:=(((now() at time zone 'America/Sao_Paulo')::date-2)+time '10:00') at time zone 'America/Sao_Paulo';
 dev uuid:=gen_random_uuid(); d date; denied boolean; result jsonb; snap jsonb; batch jsonb; alloc_a uuid; alloc_b uuid;
begin
 d:=(t at time zone 'America/Sao_Paulo')::date;
 insert into auth.users(id,raw_user_meta_data) values(a,'{"nome":"Overlap A"}'),(b,'{"nome":"Overlap B"}');
 update public.profiles set active=true where id in(a,b);
 -- Desde 20261119121134, revisão (admin) exige a mesma empresa.
 with emp as (insert into public.empresas(nome,ativo,created_by) values('Empresa overlap teste',true,a) returning id)
 update public.profiles set empresa_id=(select id from emp) where id in(a,b);
 perform set_config('request.jwt.claim.sub',a::text,true); set local role authenticated;
 insert into public.capture_devices(profile_id,device_id) values(a,dev);
 insert into public.projetos(id,nome,status) values(p,'Overlap project','em_andamento');
 insert into public.apontamentos(profile_id,projeto_id,descricao,modo,status,hora_inicio)
 values(a,p,'Timer','ponto','em_andamento',clock_timestamp()-interval '1 second') returning id,timer_session_id into e,sid;
 perform public.stop_project_timer(e);
 perform public.ajustar_horario_cronometro(e,t,t+interval '10 minutes');
 -- PostgreSQL fixture writes; the actual adjustment and direct attack tests use authenticated.
 reset role;
 insert into public.apontamentos(profile_id,data,descricao,horas_gastas,modo,status,approval_status,tipo)
 values(a,d,'Daily',600.0/3600,'manual','finalizado','aprovado','interno') returning id into c;
 insert into public.activity_daily(profile_id,day,context_key,context_label,review_label,detected_seconds,confirmed_seconds,first_seen_at,last_seen_at,apontamento_id,app,project_hint)
 values(a,d,'app:overlap-daily.exe','Daily','Daily',600,600,t+interval '10 minutes',t+interval '19 minutes',c,'Outros','A classificar');
 set local role authenticated;
 -- RED on the previous RPC: confirmed legacy window rejects the extension.
 result:=public.ajustar_horario_cronometro(e,t,t+interval '15 minutes');
 if (select confirmed_seconds from public.activity_daily where profile_id=a and context_key='app:overlap-daily.exe')<>300
 or not exists(select 1 from public.apontamentos where id=c and abs(horas_gastas-300.0/3600)<0.00000001 and approval_status='aprovado')
 then raise exception 'FAIL partial overlap did not preserve 5 minutes outside'; end if;
 if abs((select sum(horas_gastas)*3600 from public.apontamentos where profile_id=a and data=d)-1200)>0.0001
 then raise exception 'FAIL duplicated daily total'; end if;
 perform public.ajustar_horario_cronometro(e,t,t+interval '15 minutes');
 perform public.ajustar_horario_cronometro(e,t,t+interval '12 minutes');
 select jsonb_agg(jsonb_build_object('minute_start',t+interval '10 minutes'+i*interval '1 minute',
 'active_seconds',60,'context_key','app:overlap-daily.exe','context_label','Daily','app','Outros','project_hint','A classificar'))
 into batch from generate_series(0,9) i;
 perform public.ingest_activity_day(dev,d,now(),batch);
 if (select detected_seconds from public.activity_daily where profile_id=a and context_key='app:overlap-daily.exe')<>300
 then raise exception 'FAIL offline resend restored previously debited capture'; end if;
 perform public.ajustar_horario_cronometro(e,t,t+interval '15 minutes');
 if (select confirmed_seconds from public.activity_daily where profile_id=a and context_key='app:overlap-daily.exe')<>300
 then raise exception 'FAIL retry/shrink/reextend debited the same window twice'; end if;
 denied:=false;
 begin perform public.confirm_daily_activity(d,'app:overlap-daily.exe','Daily');
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL discounted time can be reconfirmed immediately'; end if;
 denied:=false;
 begin update public.apontamentos set horas_gastas=0 where id=c;
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL approved direct reduction allowed'; end if;
 denied:=false;
 begin update public.apontamentos set hora_fim=t+interval '16 minutes' where id=e;
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL direct timer adjustment allowed'; end if;
 reset role;
 -- A second confirmed source is fully covered by a later extension.
 insert into public.apontamentos(profile_id,data,descricao,horas_gastas,modo,status,approval_status,tipo)
 values(a,d,'Fully covered',120.0/3600,'manual','finalizado','aprovado','interno') returning id into full_entry;
 insert into public.activity_daily(profile_id,day,context_key,context_label,review_label,detected_seconds,confirmed_seconds,first_seen_at,last_seen_at,apontamento_id,app,project_hint)
 values(a,d,'app:overlap-full.exe','Fully covered','Fully covered',120,120,t+interval '15 minutes',t+interval '16 minutes',full_entry,'Outros','A classificar');
 -- One confirmed minute, still submitted; partial coverage must retain 30 s.
 insert into public.apontamentos(profile_id,data,descricao,horas_gastas,modo,status,approval_status,tipo)
 values(a,d,'Suggestion',60.0/3600,'manual','finalizado','enviado','interno') returning id into suggestion_entry;
 insert into public.activity_suggestions(profile_id,device_id,minute_start,active_seconds,context_key,context_label,state,atividade,apontamento_id,reviewed_at,app,project_hint,classification)
 values(a,dev,t+interval '17 minutes',60,'app:overlap-suggestion.exe','Suggestion','confirmado','Suggestion',suggestion_entry,now(),'Outros','A classificar','a_classificar');
 set local role authenticated;
 perform public.ajustar_horario_cronometro(e,t,t+interval '17 minutes 30 seconds');
 if exists(select 1 from public.apontamentos where id=full_entry)
 or not exists(select 1 from public.activity_daily where profile_id=a and context_key='app:overlap-full.exe' and confirmed_seconds=0 and apontamento_id is null)
 then raise exception 'FAIL fully covered source not cleaned'; end if;
 if not exists(select 1 from public.activity_suggestions where profile_id=a and context_key='app:overlap-suggestion.exe' and active_seconds=30)
 or not exists(select 1 from public.apontamentos where id=suggestion_entry and abs(horas_gastas-30.0/3600)<0.00000001 and approval_status='enviado')
 then raise exception 'FAIL submitted suggestion loses outside time or status'; end if;
 perform public.ajustar_horario_cronometro(e,t,t+interval '17 minutes 30 seconds');
 if (select active_seconds from public.activity_suggestions where profile_id=a and context_key='app:overlap-suggestion.exe')<>30 then raise exception 'FAIL minute retry'; end if;
 -- Test an approved suggestion and an approved timer too.
 reset role;
 update public.profiles set role='admin' where id=a;
 set local role authenticated;
 update public.apontamentos set approval_status='aprovado' where id=suggestion_entry;
 update public.apontamentos set approval_status='enviado' where id=e;
 update public.apontamentos set approval_status='aprovado' where id=e;
 perform public.ajustar_horario_cronometro(e,t,t+interval '18 minutes');
 if exists(select 1 from public.apontamentos where id=suggestion_entry)
 or exists(select 1 from public.activity_suggestions where profile_id=a and context_key='app:overlap-suggestion.exe')
 then raise exception 'FAIL fully covered approved suggestion'; end if;
 if not exists(select 1 from public.apontamentos where id=e and approval_status='aprovado' and timer_seconds=1080)
 then raise exception 'FAIL approved timer not adjusted'; end if;
 -- Suggestion-only evidence must not reappear through a later V1 resend.
 perform public.ajustar_horario_cronometro(e,t,t+interval '15 minutes');
 perform public.ingest_activity_day(dev,d,now()+interval '1 second',jsonb_build_array(jsonb_build_object(
 'minute_start',t+interval '17 minutes','active_seconds',60,'context_key','app:overlap-suggestion.exe',
 'context_label','Suggestion','app','Outros','project_hint','A classificar')));
 if exists(select 1 from public.activity_daily where profile_id=a and context_key='app:overlap-suggestion.exe' and detected_seconds>0)
 then raise exception 'FAIL suggestion ledger did not suppress offline daily capture'; end if;
 perform public.ajustar_horario_cronometro(e,t,t+interval '18 minutes');
 reset role; update public.profiles set role='employee' where id=a; set local role authenticated;
 -- Inject a late failure: submitted manual timer itself is immutable.
 insert into public.apontamentos(profile_id,projeto_id,descricao,modo,status,hora_inicio)
 values(a,p,'Late failure','ponto','em_andamento',clock_timestamp()-interval '1 second') returning id into failing;
 perform public.stop_project_timer(failing);
 perform public.ajustar_horario_cronometro(failing,t+interval '30 minutes',t+interval '31 minutes');
 update public.apontamentos set approval_status='enviado' where id=failing;
 reset role;
 insert into public.apontamentos(profile_id,data,descricao,horas_gastas,modo,status,approval_status,tipo)
 values(a,d,'Atomic capture',60.0/3600,'manual','finalizado','aprovado','interno') returning id into full_entry;
 insert into public.activity_daily(profile_id,day,context_key,context_label,review_label,detected_seconds,confirmed_seconds,first_seen_at,last_seen_at,apontamento_id,app,project_hint)
 values(a,d,'app:overlap-atomic.exe','Atomic','Atomic capture',60,60,t+interval '31 minutes',t+interval '31 minutes',full_entry,'Outros','A classificar');
 select jsonb_build_object('daily',(select to_jsonb(x) from public.activity_daily x where apontamento_id=full_entry),
 'entry',(select to_jsonb(x) from public.apontamentos x where id=full_entry),
 'session',(select to_jsonb(x) from public.project_timer_sessions x where original_entry_id=failing)) into snap;
 set local role authenticated; denied:=false;
 begin perform public.ajustar_horario_cronometro(failing,t+interval '30 minutes',t+interval '32 minutes');
 exception when raise_exception then
  if sqlerrm not like '%enviado está bloqueado%' then raise; end if; denied:=true;
 end;
 if not denied then raise exception 'FAIL expected injected late failure'; end if;
 reset role;
 if snap is distinct from jsonb_build_object('daily',(select to_jsonb(x) from public.activity_daily x where apontamento_id=full_entry),
 'entry',(select to_jsonb(x) from public.apontamentos x where id=full_entry),
 'session',(select to_jsonb(x) from public.project_timer_sessions x where original_entry_id=failing))
 then raise exception 'FAIL operation left partial state'; end if;
 if exists(select 1 from private.project_timer_write_context where profile_id=a) then raise exception 'FAIL leaked capability'; end if;
 if exists(select 1 from private.legacy_timer_overlap_debits where profile_id=a and source_key=d::text||'/app:overlap-atomic.exe')
 then raise exception 'FAIL rolled back operation left debit'; end if;
 -- Proportional splits preserve destinations and conserve milliseconds.
 insert into public.apontamentos(profile_id,data,descricao,horas_gastas,modo,status,approval_status,tipo)
 values(a,d,'Allocation A',60.0/3600,'manual','finalizado','aprovado','interno') returning id into alloc_a;
 insert into public.apontamentos(profile_id,data,descricao,horas_gastas,modo,status,approval_status,tipo)
 values(a,d,'Allocation B',60.0/3600,'manual','finalizado','aprovado','interno') returning id into alloc_b;
 insert into public.activity_daily(profile_id,day,context_key,context_label,app,project_hint,detected_seconds,confirmed_seconds,first_seen_at,last_seen_at)
 values(a,d,'app:overlap-allocated.exe','Allocated','Outros','A classificar',120,120,t+interval '40 minutes',t+interval '41 minutes');
 insert into public.activity_allocations(profile_id,day,context_key,seconds,descricao,apontamento_id)
 values(a,d,'app:overlap-allocated.exe',60,'Allocation A',alloc_a),(a,d,'app:overlap-allocated.exe',60,'Allocation B',alloc_b);
 set local role authenticated;
 perform public.ajustar_horario_cronometro(e,t,t+interval '41 minutes');
 if (select sum(seconds) from public.activity_allocations where profile_id=a)<>60
 or exists(select 1 from public.activity_allocations where profile_id=a and seconds<>30)
 or exists(select 1 from public.apontamentos where id in(alloc_a,alloc_b) and abs(horas_gastas-30.0/3600)>0.00000001)
 then raise exception 'FAIL proportional debit'; end if;
 denied:=false; begin update public.apontamentos set horas_gastas=0 where id=alloc_a;
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL allocation guard loosened'; end if;
 perform public.ajustar_horario_cronometro(e,t,t+interval '42 minutes');
 if exists(select 1 from public.activity_allocations where profile_id=a)
 or exists(select 1 from public.apontamentos where id in(alloc_a,alloc_b))
 then raise exception 'FAIL fully covered allocations'; end if;
 reset role;
 -- Source milliseconds and official hour precision must clean up consistently.
 insert into public.apontamentos(profile_id,data,descricao,horas_gastas,modo,status,approval_status,tipo)
 values(a,d,'Fractional source',0.001/3600,'manual','finalizado','aprovado','interno') returning id into full_entry;
 insert into public.activity_daily(profile_id,day,context_key,context_label,app,project_hint,detected_seconds,confirmed_seconds,first_seen_at,last_seen_at,apontamento_id)
 values(a,d,'app:overlap-fraction.exe','Fraction','Outros','A classificar',0.001,0.001,t+interval '50 minutes',t+interval '50 minutes',full_entry);
 set local role authenticated;
 perform public.ajustar_horario_cronometro(e,t,t+interval '50 minutes 0.0004 seconds');
 if (select confirmed_seconds from public.activity_daily where profile_id=a and context_key='app:overlap-fraction.exe')<>0.001
 then raise exception 'FAIL submillisecond carry was rounded too early'; end if;
 perform public.ajustar_horario_cronometro(e,t,t+interval '50 minutes 0.0008 seconds');
 if exists(select 1 from public.apontamentos where id=full_entry)
 or not exists(select 1 from public.activity_daily where profile_id=a and context_key='app:overlap-fraction.exe' and confirmed_seconds=0 and apontamento_id is null)
 then raise exception 'FAIL fractional zero source remained linked'; end if;
 reset role;
 -- Two raw site hashes normalize to one minute. Debit the 5s window once.
 insert into public.activity_daily(profile_id,day,context_key,context_label,app,project_hint,detected_seconds,confirmed_seconds,first_seen_at,last_seen_at)
 values(a,d,'site:double.example','Double','Outros','A classificar',20,0,t+interval '60 minutes',t+interval '60 minutes');
 set local role authenticated;
 perform public.ajustar_horario_cronometro(e,t,t+interval '60 minutes 5 seconds');
 perform public.ajustar_horario_cronometro(e,t,t+interval '60 minutes');
 perform public.ingest_activity_day(dev,d,now()+interval '2 seconds',jsonb_build_array(
 jsonb_build_object('minute_start',t+interval '60 minutes','active_seconds',10,'context_key','site:double.example:aaaaaaaaaaaaaaaa',
 'context_label','Double','app','Outros','project_hint','A classificar'),
 jsonb_build_object('minute_start',t+interval '60 minutes','active_seconds',10,'context_key','site:double.example:bbbbbbbbbbbbbbbb',
 'context_label','Double','app','Outros','project_hint','A classificar')));
 if (select detected_seconds from public.activity_daily where profile_id=a and context_key='site:double.example')<>15
 then raise exception 'FAIL normalized duplicate minute debited twice'; end if;
 reset role;
 -- Distinct confirmed URL hashes must have distinct debit identities.
 insert into public.apontamentos(profile_id,data,descricao,horas_gastas,modo,status,approval_status,tipo)
 values(a,d,'Collision A',20.0/3600,'manual','finalizado','aprovado','interno') returning id into alloc_a;
 insert into public.apontamentos(profile_id,data,descricao,horas_gastas,modo,status,approval_status,tipo)
 values(a,d,'Collision B',20.0/3600,'manual','finalizado','enviado','interno') returning id into alloc_b;
 insert into public.activity_suggestions(profile_id,device_id,minute_start,active_seconds,context_key,context_label,state,atividade,apontamento_id,reviewed_at,app,project_hint,classification)
 values(a,dev,t+interval '70 minutes',20,'site:collision.example:aaaaaaaaaaaaaaaa','Collision','confirmado','Collision A',alloc_a,now(),'Outros','A classificar','a_classificar'),
 (a,dev,t+interval '70 minutes',20,'site:collision.example:bbbbbbbbbbbbbbbb','Collision','confirmado','Collision B',alloc_b,now(),'Outros','A classificar','a_classificar');
 set local role authenticated;
 perform public.ajustar_horario_cronometro(e,t,t+interval '70 minutes 5 seconds');
 perform public.ajustar_horario_cronometro(e,t,t+interval '70 minutes 5 seconds');
 if exists(select 1 from public.activity_suggestions where profile_id=a and minute_start=t+interval '70 minutes' and active_seconds<>15)
 or abs((select sum(horas_gastas)*3600 from public.apontamentos where id in(alloc_a,alloc_b))-30)>0.0001
 then raise exception 'FAIL colliding canonical suggestions were skipped or charged twice'; end if;
 perform public.ajustar_horario_cronometro(e,t,t+interval '71 minutes');
 if exists(select 1 from public.apontamentos where id in(alloc_a,alloc_b))
 or exists(select 1 from public.activity_suggestions where profile_id=a and minute_start=t+interval '70 minutes')
 then raise exception 'FAIL fully covered canonical collision'; end if;
 reset role;
 perform set_config('request.jwt.claim.sub',b::text,true); set local role authenticated;
 denied:=false; begin perform public.ajustar_horario_cronometro(e,t,t+interval '20 minutes'); exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL different owner'; end if;
 reset role;
 if has_table_privilege('authenticated','private.legacy_timer_overlap_debits','INSERT')
 or has_table_privilege('authenticated','private.project_timer_write_context','INSERT')
 then raise exception 'FAIL public debit/capability write permission'; end if;
 raise notice 'PASS legacy timer precedence, partial/full capture, submitted/approved suggestions, retries, guards and atomic failure';
end $test$;
rollback;
