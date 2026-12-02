begin;
do $$
declare
 uid uuid:=gen_random_uuid(); device uuid:=gen_random_uuid();
 fake_day date:=(now() at time zone 'America/Sao_Paulo')::date;
 restante numeric;
begin
 insert into auth.users(id,raw_user_meta_data) values(uid,'{"nome":"SQL rollback fixture"}');
 update public.profiles set active=true where id=uid;
 perform set_config('request.jwt.claim.sub',uid::text,true);
 set local role authenticated;
 -- Lote real: cria activity_daily com saldo não confirmado.
 perform public.ingest_activity_day(device,fake_day,now(),
  jsonb_build_array(jsonb_build_object(
   'minute_start',(fake_day::text||' 09:00:00')::timestamp at time zone 'America/Sao_Paulo',
   'active_seconds',30,'context_key','app:empty-batch-test.exe',
   'context_label','Empty batch test','app','empty-batch-test.exe','project_hint','A classificar')));
 if not exists(select 1 from public.activity_daily where profile_id=uid and day=fake_day and context_key='app:empty-batch-test.exe') then
  raise exception 'FAIL setup: linha real não foi criada'; end if;
 -- Sonda de registro de dispositivo (lote vazio) não pode apagar o que já existe.
 perform public.ingest_activity_day(device,fake_day,now(),'[]'::jsonb);
 select detected_seconds-confirmed_seconds into restante from public.activity_daily
  where profile_id=uid and day=fake_day and context_key='app:empty-batch-test.exe';
 if restante is null then raise exception 'FAIL: lote vazio apagou activity_daily'; end if;
 if restante<>30 then raise exception 'FAIL: saldo pendente alterado por lote vazio (%)',restante; end if;
 reset role;
end $$;
rollback;
