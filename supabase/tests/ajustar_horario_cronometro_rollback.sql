begin;
do $test$
declare
 a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); project_id uuid:=gen_random_uuid(); device uuid:=gen_random_uuid();
 e uuid; running uuid; split_entry uuid; sid uuid; result jsonb; before_session jsonb;
 denied boolean; base timestamptz:=(((now() at time zone 'America/Sao_Paulo')::date-1)+time '10:00') at time zone 'America/Sao_Paulo';
 boundary timestamptz:=((now() at time zone 'America/Sao_Paulo')::date)::timestamp at time zone 'America/Sao_Paulo';
begin
 insert into auth.users(id,raw_user_meta_data) values(a,'{"nome":"Timer adjust A"}'),(b,'{"nome":"Timer adjust B"}');
 update public.profiles set active=true where id in(a,b);
 perform set_config('request.jwt.claim.sub',a::text,true); set local role authenticated;
 insert into public.capture_devices(profile_id,device_id) values(a,device);
 insert into public.projetos(id,nome,status) values(project_id,'Timer adjust project','em_andamento');
 insert into public.apontamentos(profile_id,projeto_id,descricao,detalhe,modo,status,hora_inicio)
 values(a,project_id,'Título do cronômetro','Detalhe preservado','ponto','em_andamento',clock_timestamp()-interval '1 second')
 returning id,timer_session_id into e,sid;
 perform public.stop_project_timer(e);
 result:=public.ajustar_horario_cronometro(e,base,base+interval '10 minutes');
 if not exists(select 1 from public.project_timer_sessions s where s.id=sid and started_at=base
   and stopped_at=base+interval '10 minutes' and total_seconds=600 and s.result->>'adjusted_at' is not null
   and (s.result->>'total_seconds')::numeric=600) then raise exception 'FAIL session/receipt not adjusted'; end if;
 if not exists(select 1 from public.apontamentos where id=e and hora_inicio=base
   and hora_fim=base+interval '10 minutes' and timer_seconds=600 and abs(horas_gastas-600.0/3600)<0.00000001
   and data=(base at time zone 'America/Sao_Paulo')::date and detalhe='Detalhe preservado') then
   raise exception 'FAIL entry not adjusted consistently'; end if;
 if (public.stop_project_timer(e)->>'total_seconds')::numeric<>600 then raise exception 'FAIL stop retry returns stale receipt'; end if;
 denied:=false;
 begin update public.apontamentos set hora_inicio=base+interval '1 second' where id=e;
 exception when raise_exception then
   if sqlerrm not like '%os intervalos da sessão são imutáveis%' then raise; end if; denied:=true;
 end;
 if not denied then raise exception 'FAIL direct update bypasses guard'; end if;
 denied:=false;
 begin perform public.ajustar_horario_cronometro(e,base,base);
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL equal endpoints'; end if;
 denied:=false;
 begin perform public.ajustar_horario_cronometro(e,base,base-interval '1 second');
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL reversed endpoints'; end if;
 perform set_config('request.jwt.claim.sub',b::text,true);
 denied:=false;
 begin perform public.ajustar_horario_cronometro(e,base,base+interval '1 minute');
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL other owner adjusted timer'; end if;
 perform set_config('request.jwt.claim.sub',a::text,true);
 insert into public.apontamentos(profile_id,projeto_id,descricao,modo,status,hora_inicio)
 values(a,project_id,'Running timer','ponto','em_andamento',clock_timestamp()-interval '1 second') returning id into running;
 denied:=false;
 begin perform public.ajustar_horario_cronometro(running,base,base+interval '1 minute');
 exception when raise_exception then
   if sqlerrm not like '%Pare o cronômetro antes%' then raise; end if; denied:=true;
 end;
 if not denied then raise exception 'FAIL running timer adjusted'; end if;
 perform public.stop_project_timer(running);
 denied:=false;
 begin delete from public.apontamentos where id=e;
 exception when raise_exception then
   if sqlerrm not like '%não podem ser apagados%' then raise; end if; denied:=true;
 end;
 if not denied then raise exception 'FAIL direct timer delete allowed'; end if;

 -- Corrected manual intervals must immediately recompute captured project time.
 perform public.ingest_activity_segments_v2(device,now(),jsonb_build_array(jsonb_build_object(
   'segment_id',gen_random_uuid(),'start_at',base-interval '5 minutes','end_at',base+interval '15 minutes',
   'active_seconds',1200,'context_key','app:adjust-test.exe','context_label','Editor','project_id',project_id)));
 if (select accounted_seconds from public.project_activity_buckets where profile_id=a)<>600 then
   raise exception 'FAIL initial timer precedence'; end if;
 perform public.ajustar_horario_cronometro(e,base+interval '5 minutes',base+interval '8 minutes');
 if (select accounted_seconds from public.project_activity_buckets where profile_id=a)<>1020 then
   raise exception 'FAIL adjusted interval did not restore uncovered capture'; end if;

 -- Existing split sessions and newly requested cross-day intervals are both out of scope.
 insert into public.apontamentos(profile_id,projeto_id,descricao,modo,status,hora_inicio)
 values(a,project_id,'Split session','ponto','em_andamento',boundary-interval '1 second') returning id into split_entry;
 perform public.stop_project_timer(split_entry);
 denied:=false;
 begin perform public.ajustar_horario_cronometro(split_entry,base,base+interval '1 minute');
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL existing split session accepted'; end if;
 select to_jsonb(s) into before_session from public.project_timer_sessions s where s.id=sid;
 denied:=false;
 begin perform public.ajustar_horario_cronometro(e,boundary-interval '1 minute',boundary+interval '1 minute');
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL adjustment created a cross-day session without redistribution'; end if;
 if before_session is distinct from (select to_jsonb(s) from public.project_timer_sessions s where s.id=sid) then
   raise exception 'FAIL rejected adjustment changed session'; end if;
 reset role;
 if exists(select 1 from private.project_timer_write_context where profile_id=a) then
   raise exception 'FAIL private write capability left behind'; end if;
 if has_function_privilege('anon','public.ajustar_horario_cronometro(uuid,timestamp with time zone,timestamp with time zone)','EXECUTE') then
   raise exception 'FAIL anonymous adjustment entry point'; end if;
 raise notice 'PASS timer adjustment: ownership, running state, interval, guards, receipt and capture reconciliation';
end $test$;
rollback;
