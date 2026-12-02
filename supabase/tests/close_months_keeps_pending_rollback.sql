begin;
do $$
declare
 uid uuid:=gen_random_uuid();
 mes_passado date:=(date_trunc('month',now() at time zone 'America/Sao_Paulo')-interval '1 month')::date;
 dia_passado date:=mes_passado+1;
 resultado jsonb;
begin
 insert into auth.users(id,raw_user_meta_data) values(uid,'{"nome":"SQL rollback fixture"}');
 update public.profiles set active=true where id=uid;
 insert into public.activity_daily(profile_id,day,context_key,context_label,app,project_hint,
  detected_seconds,confirmed_seconds,first_seen_at,last_seen_at)
 values
  (uid,dia_passado,'app:close-months-pending.exe','Pendente teste','Editor','A classificar',600,0,now(),now()),
  (uid,dia_passado,'app:close-months-done.exe','Confirmado teste','Editor','A classificar',600,600,now(),now());
 resultado:=private.close_activity_months_for(uid);
 if (resultado->>'archived_months')::int<>1 then raise exception 'FAIL: deveria arquivar 1 mês (%)',resultado; end if;
 if not exists(select 1 from public.activity_daily where profile_id=uid and context_key='app:close-months-pending.exe') then
  raise exception 'FAIL: linha pendente foi apagada no fechamento do mês'; end if;
 if exists(select 1 from public.activity_daily where profile_id=uid and context_key='app:close-months-done.exe') then
  raise exception 'FAIL: linha já confirmada deveria ter sido limpa'; end if;
 if not exists(select 1 from public.activity_monthly_summaries where profile_id=uid and month_start=mes_passado) then
  raise exception 'FAIL: resumo mensal não foi criado'; end if;
 -- Simula o próximo ciclo de sync do agente chamando de novo (mês já arquivado).
 resultado:=private.close_activity_months_for(uid);
 if (resultado->>'archived_months')::int<>0 then raise exception 'FAIL: não deveria re-arquivar (%)',resultado; end if;
 if not exists(select 1 from public.activity_daily where profile_id=uid and context_key='app:close-months-pending.exe') then
  raise exception 'FAIL: linha pendente sumiu numa segunda chamada (bug real: fechamento repetido apagava dado reconstruído)'; end if;
end $$;
rollback;
