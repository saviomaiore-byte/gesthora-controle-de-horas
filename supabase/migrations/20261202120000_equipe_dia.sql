-- Equipe › pessoa (02/12/2026): o gestor vê o dia da pessoa no mesmo formato do
-- Início (relógio + lista). As tabelas de captura só deixam o dono ler, então
-- esta função entrega o dia inteiro em um JSON, com a mesma regra de acesso de
-- equipe_registros/equipe_pendentes (gestor ou admin da mesma empresa). Só leitura.
create or replace function public.equipe_dia(p_profile uuid, p_dia date)
returns jsonb language plpgsql stable security definer set search_path to '' as $function$
declare
 ini timestamptz:=(p_dia::timestamp at time zone 'America/Sao_Paulo');
 fim timestamptz:=((p_dia+1)::timestamp at time zone 'America/Sao_Paulo');
 semana date:=date_trunc('week',p_dia)::date;
begin
 if not private.gestor_da_empresa_de(p_profile) then raise exception 'Sem acesso a esta pessoa'; end if;
 if p_dia is null or p_dia>(now() at time zone 'America/Sao_Paulo')::date then raise exception 'Dia inválido'; end if;
 return jsonb_build_object(
  'atividades',coalesce((select jsonb_agg(jsonb_build_object(
    'context_key',d.context_key,'context_label',d.context_label,'review_label',d.review_label,'app',d.app,
    'detected_seconds',d.detected_seconds,'confirmed_seconds',d.confirmed_seconds,
    'first_seen_at',d.first_seen_at,'last_seen_at',d.last_seen_at) order by d.first_seen_at)
   from public.activity_daily d where d.profile_id=p_profile and d.day=p_dia),'[]'::jsonb),
  'segmentos_v2',coalesce((select jsonb_agg(jsonb_build_object(
    'context_key',s.context_key,'context_label',s.context_label,'raw_start_at',s.raw_start_at,'raw_end_at',s.raw_end_at,
    'raw_active_intervals',s.raw_active_intervals::text,'raw_active_seconds',s.raw_active_seconds) order by s.raw_start_at)
   from public.activity_capture_segments s where s.profile_id=p_profile and s.raw_start_at>=ini and s.raw_start_at<fim),'[]'::jsonb),
  'segmentos_v1',coalesce((select jsonb_agg(jsonb_build_object('raw_start_at',s.raw_start_at,'accounted_seconds',s.accounted_seconds) order by s.raw_start_at)
   from public.activity_minute_segments s where s.profile_id=p_profile and s.raw_start_at>=ini and s.raw_start_at<fim),'[]'::jsonb),
  'cronometros',coalesce((select jsonb_agg(jsonb_build_object('hora_inicio',a.hora_inicio,'hora_fim',a.hora_fim,'status',a.status))
   from public.apontamentos a where a.profile_id=p_profile and a.modo='ponto' and a.hora_inicio<fim and (a.hora_fim is null or a.hora_fim>ini)),'[]'::jsonb),
  'pausas',coalesce((select jsonb_agg(jsonb_build_object('started_at',c.started_at,'ended_at',c.ended_at))
   from public.capture_pauses c where c.profile_id=p_profile and c.started_at<fim and (c.ended_at is null or c.ended_at>ini)),'[]'::jsonb),
  'semana',coalesce((select jsonb_agg(jsonb_build_object('day',w.day,'confirmed_seconds',w.confirmed_seconds))
   from public.activity_daily w where w.profile_id=p_profile and w.day between semana and semana+6),'[]'::jsonb)
 );
end $function$;
revoke all on function public.equipe_dia(uuid,date) from public, anon;
grant execute on function public.equipe_dia(uuid,date) to authenticated;
