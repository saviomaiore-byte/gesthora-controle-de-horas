-- Total em atividade por dia (02/12/2026), com a mesma regra de src/activityTotal.ts:
-- captura (V2: tempo ativo; sem V2 no dia, minutos da V1 com até 60 s) fora das
-- pausas do agente, mais cronômetros, cada instante contado uma vez, até agora.
-- Usado no chip "Semana" do Início (minha_atividade_semana) e da Equipe (equipe_dia).
create or replace function private.segundos_em_atividade(p_profile uuid, p_dia date)
returns numeric language sql stable security definer set search_path to '' as $function$
 with lim as (
  select (p_dia::timestamp at time zone 'America/Sao_Paulo') as ini,
         least(((p_dia+1)::timestamp at time zone 'America/Sao_Paulo'), now()) as fim
 ), v2 as (
  select s.raw_active_intervals as m from public.activity_capture_segments s, lim
  where s.profile_id=p_profile and s.raw_start_at>=lim.ini and s.raw_start_at<((p_dia+1)::timestamp at time zone 'America/Sao_Paulo')
 ), v1 as (
  select s.raw_start_at as minuto, least(60, sum(s.accounted_seconds)) as seg from public.activity_minute_segments s, lim
  where s.profile_id=p_profile and s.raw_start_at>=lim.ini and s.raw_start_at<((p_dia+1)::timestamp at time zone 'America/Sao_Paulo')
  group by s.raw_start_at
 ), captura as (
  select case when exists(select 1 from v2)
   then (select coalesce(range_agg(m),'{}'::tstzmultirange) from v2)
   else (select coalesce(range_agg(tstzrange(minuto, minuto+make_interval(secs=>seg::double precision))),'{}'::tstzmultirange) from v1 where seg>0)
  end as m
 ), pausas as (
  select coalesce(range_agg(tstzrange(c.started_at, coalesce(c.ended_at, now()))),'{}'::tstzmultirange) as m
  from public.capture_pauses c, lim where c.profile_id=p_profile and c.started_at<lim.fim and coalesce(c.ended_at, now())>c.started_at and (c.ended_at is null or c.ended_at>lim.ini)
 ), cron as (
  select coalesce(range_agg(tstzrange(a.hora_inicio, coalesce(a.hora_fim, now()))),'{}'::tstzmultirange) as m
  from public.apontamentos a, lim
  where a.profile_id=p_profile and a.modo='ponto' and a.hora_inicio is not null and (a.hora_fim is not null or a.status='em_andamento')
   and a.hora_inicio<lim.fim and (a.hora_fim is null or a.hora_fim>lim.ini) and coalesce(a.hora_fim, now())>a.hora_inicio
 ), total as (
  select (((select m from captura) - (select m from pausas)) + (select m from cron)) * tstzmultirange(tstzrange(lim.ini, lim.fim)) as m
  from lim where lim.fim>lim.ini
 )
 select coalesce(round(sum(extract(epoch from upper(r)-lower(r)))),0) from total, unnest(total.m) r
$function$;
revoke all on function private.segundos_em_atividade(uuid,date) from public, anon, authenticated;

create or replace function public.minha_atividade_semana(p_dia date)
returns table(dia date, segundos numeric) language sql stable security definer set search_path to '' as $function$
 select d::date, private.segundos_em_atividade((select auth.uid()), d::date)
 from generate_series(date_trunc('week',p_dia)::date, least(date_trunc('week',p_dia)::date+6, (now() at time zone 'America/Sao_Paulo')::date), interval '1 day') d
 where (select auth.uid()) is not null and (select private.current_role()) is not null
 order by 1
$function$;
revoke all on function public.minha_atividade_semana(date) from public, anon;
grant execute on function public.minha_atividade_semana(date) to authenticated;

-- equipe_dia passa a entregar também o total em atividade de cada dia da semana.
do $mig$
declare def text; alvo text:='  ''semana'',coalesce((select jsonb_agg(';
begin
 def:=pg_get_functiondef('public.equipe_dia(uuid,date)'::regprocedure);
 if def like '%semana_atividade%' then raise notice 'já aplicado'; return; end if;
 if (length(def)-length(replace(def,alvo,'')))/length(alvo)<>1 then raise exception 'equipe_dia mudou; revisar a migração'; end if;
 execute replace(def,alvo,'  ''semana_atividade'',coalesce((select jsonb_agg(jsonb_build_object(''day'',d::date,''segundos'',private.segundos_em_atividade(p_profile,d::date)) order by d)
   from generate_series(semana,least(semana+6,(now() at time zone ''America/Sao_Paulo'')::date),interval ''1 day'') d),''[]''::jsonb),
'||alvo);
end $mig$;
