begin;
do $test$
declare
 a uuid:=gen_random_uuid(); device uuid:=gen_random_uuid(); d date:=(now() at time zone 'America/Sao_Paulo')::date-1;
 started timestamptz:=(((now() at time zone 'America/Sao_Paulo')::date-1)+time '09:00') at time zone 'America/Sao_Paulo';
 cap timestamptz:=now(); entry uuid; result jsonb; retry jsonb; rows jsonb;
begin
 insert into auth.users(id,raw_user_meta_data) values(a,'{"nome":"Split rollback fixture"}');
 update public.profiles set active=true where id=a;
 insert into public.capture_devices(profile_id,device_id) values(a,device);
 insert into public.capture_days(profile_id,day,captured_at) values(a,d,cap);
 insert into public.activity_daily(profile_id,day,context_key,context_label,app,project_hint,detected_seconds,first_seen_at,last_seen_at)
 values(a,d,'app:test.exe','HOUR-COUNTER - Visual Studio Code','Visual Studio Code','A classificar',9000,started,started+interval '150 minutes');
 perform set_config('request.jwt.claim.sub',a::text,true);
 set local role authenticated;
 entry:=public.confirm_daily_activity(d,'app:test.exe','Merged work');
 result:=public.split_confirmed_daily_activity(d,'app:test.exe',gen_random_uuid(),'Teste dividir','Descrição de teste',3600,null,null,null);
 if (result->>'remaining_seconds')::numeric<>5400 then raise exception 'FAIL remaining source should be 5400 seconds'; end if;
 if (result->>'split_seconds')::numeric<>3600 then raise exception 'FAIL child should be 3600 seconds'; end if;
 if not exists(select 1 from public.apontamentos where id=(result->>'child_entry_id')::uuid and descricao='Teste dividir' and detalhe='Descrição de teste' and horas_gastas=1) then raise exception 'FAIL child official record'; end if;
 if (select confirmed_seconds from public.activity_daily where profile_id=a and day=d and context_key='app:test.exe')<>5400 then raise exception 'FAIL daily confirmed debit'; end if;
 if (select horas_gastas from public.apontamentos where id=entry)<>1.5 then raise exception 'FAIL parent hours reduced'; end if;
 retry:=public.split_confirmed_daily_activity(d,'app:test.exe',(result->>'request_id')::uuid,'Teste dividir','Descrição de teste',3600,null,null,null);
 if retry->>'child_entry_id'<>result->>'child_entry_id' then raise exception 'FAIL retry created another child'; end if;
 select jsonb_agg(jsonb_build_object('minute_start',started+g*interval '1 minute','active_seconds',60,
  'context_key','app:test.exe','context_label','HOUR-COUNTER - Visual Studio Code','app','Visual Studio Code','project_hint','A classificar') order by g)
 into rows from generate_series(0,149) g;
 perform public.ingest_activity_day(device,d,now(),rows);
 if (select detected_seconds from public.activity_daily where profile_id=a and day=d and context_key='app:test.exe')<>5400 then raise exception 'FAIL reingest restored split time'; end if;
end;
$test$;
rollback;
