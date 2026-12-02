begin;

-- Mesmo padrão de equipe_registros: gestor/admin da mesma empresa vê os
-- pendentes (ainda não confirmados) de uma pessoa específica, igual à tela
-- de Registros mostra pra ela mesma. Só leitura — confirmar continua sendo
-- exclusivo da própria pessoa. Replica os mesmos filtros e a mesma fonte de
-- segmentos que RecordsContent.tsx usa, pra alimentar o mesmo encaixe
-- (aggregateByContext/packSequentially/globalIdleGaps) no front.
create or replace function public.equipe_pendentes(p_profile uuid, p_de date, p_ate date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare result jsonb; proximo_dia date:=p_ate+1;
begin
 if not private.gestor_da_empresa_de(p_profile) then raise exception 'Sem acesso a esta pessoa'; end if;
 if p_de is null or p_ate is null or p_ate<p_de or p_ate-p_de>400 then raise exception 'Período inválido'; end if;
 select jsonb_build_object(
  'v1',coalesce((select jsonb_agg(jsonb_build_object(
    'day',d.day,'context_key',d.context_key,'context_label',d.context_label,'review_label',d.review_label,
    'apontamento_id',d.apontamento_id,'projeto_id',d.projeto_id,'app',d.app,'project_hint',d.project_hint,
    'detected_seconds',d.detected_seconds,'confirmed_seconds',d.confirmed_seconds,
    'first_seen_at',d.first_seen_at,'last_seen_at',d.last_seen_at))
   from public.activity_daily d
   where d.profile_id=p_profile and d.day between p_de and p_ate
    and d.apontamento_id is null and d.detected_seconds-d.confirmed_seconds>300
    and not exists(select 1 from public.project_activity_buckets b2 where b2.profile_id=p_profile and b2.day=d.day)
    and not exists(select 1 from public.activity_allocations al where al.profile_id=p_profile and al.day=d.day and al.context_key=d.context_key)
  ),'[]'::jsonb),
  'v2',coalesce((select jsonb_agg(jsonb_build_object(
    'id',b.id,'day',b.day,'context_key',b.context_key,'review_label',b.review_label,'accounted_seconds',b.accounted_seconds))
   from public.project_activity_buckets b
   where b.profile_id=p_profile and b.day between p_de and p_ate
    and b.projeto_id is null and b.apontamento_id is null and b.accounted_seconds>300
  ),'[]'::jsonb),
  'segmentos_v1',coalesce((select jsonb_agg(jsonb_build_object(
    'context_key',s.context_key,'raw_start_at',s.raw_start_at,'raw_end_at',s.raw_end_at,'accounted_seconds',s.accounted_seconds))
   from public.activity_minute_segments s
   where s.profile_id=p_profile
    and s.raw_start_at>=(p_de::timestamp at time zone 'America/Sao_Paulo')
    and s.raw_start_at<(proximo_dia::timestamp at time zone 'America/Sao_Paulo')
   limit 20000
  ),'[]'::jsonb),
  'segmentos_v2',coalesce((select jsonb_agg(jsonb_build_object(
    'context_key',s.context_key,'raw_start_at',s.raw_start_at,'raw_end_at',s.raw_end_at,'accounted_seconds',s.accounted_seconds,
    'projeto_id',s.projeto_id,'review_projeto_id',s.review_projeto_id,'review_cliente_id',s.review_cliente_id,'review_empresa_id',s.review_empresa_id))
   from public.activity_capture_segments s
   where s.profile_id=p_profile
    and s.raw_start_at>=(p_de::timestamp at time zone 'America/Sao_Paulo')
    and s.raw_start_at<(proximo_dia::timestamp at time zone 'America/Sao_Paulo')
   limit 20000
  ),'[]'::jsonb)
 ) into result;
 return result;
end $$;

commit;
