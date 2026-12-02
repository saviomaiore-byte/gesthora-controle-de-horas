-- close_activity_months_for roda a cada ciclo de sincronização do agente
-- (hour_counter_agent.py: sync_days -> close_completed_months, sempre que a
-- fila offline está vazia) e apagava TODO activity_daily do mês anterior ao
-- atual, sem nenhum filtro -- inclusive contextos com saldo pendente ainda
-- não revisado. Isso é o que fazia qualquer reparo manual de um dia de um mês
-- já fechado (ex.: reconstrução de 2026-10-28/29/30 a partir de
-- activity_minute_segments) sumir de novo minutos depois, silenciosamente, no
-- próximo ciclo do agente -- mesmo sintoma do bug da sonda vazia, mas numa
-- função diferente e sem relação com lote vazio.
-- Agora só apaga o que já está resolvido (sem saldo pendente e sem split em
-- aberto), igual ao filtro já usado em ingest_activity_day_core_for -- um
-- contexto ainda pendente de revisão continua visível em Registros mesmo
-- depois do mês fechar, até o usuário revisar.
create or replace function private.close_activity_months_for(p_profile uuid)
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
 uid uuid:=p_profile;
 cutoff date:=date_trunc('month',now() at time zone 'America/Sao_Paulo')::date;
 month_value date;
 source_detected numeric;
 source_confirmed numeric;
 archived_detected numeric;
 archived_confirmed numeric;
 top_label text;
 top_seconds numeric;
 row_n integer;
 archived_months integer:=0;
 deleted_rows integer:=0;
begin
 if uid is null or (select role from public.profiles where id=p_profile and active) is null then raise exception 'Acesso inativo'; end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text,1));
 for month_value in
  select distinct date_trunc('month',d.day)::date
  from public.activity_daily d
  where d.profile_id=uid and d.day<cutoff
  order by 1
 loop
  if exists(select 1 from public.activity_monthly_summaries s where s.profile_id=uid and s.month_start=month_value) then
   delete from public.activity_daily d where d.profile_id=uid and d.day>=month_value and d.day<(month_value+interval '1 month')::date
    and d.confirmed_seconds>=d.detected_seconds
    and not exists(select 1 from public.activity_capture_splits s where s.profile_id=d.profile_id and s.day=d.day and s.context_key=d.context_key);
   get diagnostics row_n=row_count;
   deleted_rows:=deleted_rows+row_n;
   continue;
  end if;

  select coalesce(sum(detected_seconds),0),coalesce(sum(confirmed_seconds),0)
   into source_detected,source_confirmed
  from public.activity_daily
  where profile_id=uid and day>=month_value and day<(month_value+interval '1 month')::date;

  insert into public.activity_monthly_summaries(profile_id,month_start,detected_seconds,confirmed_seconds,context_count,top_context_label,top_context_seconds)
  values(uid,month_value,source_detected,source_confirmed,0,'Sem atividade',0);

  insert into public.activity_monthly_contexts(profile_id,month_start,context_key,context_label,app,detected_seconds,confirmed_seconds,first_seen_at,last_seen_at)
  select uid,month_value,context_key,
   (array_agg(coalesce(review_label,context_label) order by last_seen_at desc))[1],
   (array_agg(app order by last_seen_at desc))[1],
   sum(detected_seconds)::numeric(14,3),sum(confirmed_seconds)::numeric(14,3),min(first_seen_at),max(last_seen_at)
  from public.activity_daily
  where profile_id=uid and day>=month_value and day<(month_value+interval '1 month')::date
  group by context_key;

  select coalesce(sum(detected_seconds),0),coalesce(sum(confirmed_seconds),0)
   into archived_detected,archived_confirmed
  from public.activity_monthly_contexts
  where profile_id=uid and month_start=month_value;
  if archived_detected<>source_detected or archived_confirmed<>source_confirmed then
   raise exception 'Falha ao validar o resumo mensal';
  end if;

  select context_label,detected_seconds into top_label,top_seconds
  from public.activity_monthly_contexts
  where profile_id=uid and month_start=month_value
  order by detected_seconds desc,context_label limit 1;

  update public.activity_monthly_summaries set
   detected_seconds=source_detected,confirmed_seconds=source_confirmed,
   context_count=(select count(*) from public.activity_monthly_contexts where profile_id=uid and month_start=month_value),
   top_context_label=coalesce(top_label,'Sem atividade'),top_context_seconds=coalesce(top_seconds,0),closed_at=now()
  where profile_id=uid and month_start=month_value;

  delete from public.activity_daily d where d.profile_id=uid and d.day>=month_value and d.day<(month_value+interval '1 month')::date
   and d.confirmed_seconds>=d.detected_seconds
   and not exists(select 1 from public.activity_capture_splits s where s.profile_id=d.profile_id and s.day=d.day and s.context_key=d.context_key);
  get diagnostics row_n=row_count;
  deleted_rows:=deleted_rows+row_n;
  archived_months:=archived_months+1;
 end loop;

 delete from public.capture_days c where c.profile_id=uid and c.day<cutoff
  and not exists(select 1 from public.activity_daily d where d.profile_id=uid and d.day=c.day);
 return jsonb_build_object('archived_months',archived_months,'deleted_daily_rows',deleted_rows);
end
$function$;
