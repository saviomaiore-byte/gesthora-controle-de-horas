begin;

-- As métricas de um evento (quantos apontamentos, quantas horas) precisam refletir TODO
-- mundo que apontou ali, não só quem o usuário logado tem direito de ler via entries_read
-- (profile_id=auth.uid() ou private.can_review_user). Sem isso, um funcionário comum que é
-- responsável por um evento veria a contagem/horas cortadas para só os apontamentos que ele
-- mesmo pode ler — a view já decidiu que o EVENTO é visível (via responsavel_id ou apontamento
-- próprio); a agregação, então, roda com privilégio elevado, deliberadamente ignorando a RLS
-- pessoal de apontamentos para este propósito específico.
create function private.painel_apontamentos_agg(p_evento_id uuid)
returns table(tracking_count bigint, total_horas numeric)
language sql stable security definer set search_path='' as $$
 select count(*), sum(horas_gastas) filter (where status='finalizado')
 from public.apontamentos where evento_id=p_evento_id
$$;
revoke all on function private.painel_apontamentos_agg(uuid) from public,anon,authenticated;
grant execute on function private.painel_apontamentos_agg(uuid) to authenticated;

create or replace view public.vw_painel_obrigacoes with(security_invoker=true) as
select
 e.id as evento_id,
 e.cliente_id, c.nome as cliente_nome,
 e.tipo_obrigacao_id, t.nome as tipo_nome,
 e.responsavel_id, p.full_name as responsavel_nome,
 e.status, e.vencimento,
 coalesce(ag.tracking_count,0) as tracking_count,
 coalesce(ag.total_horas,0) as total_horas,
 case when e.status not in ('concluido','cancelado')
   and e.vencimento<(now() at time zone 'America/Sao_Paulo')::date
  then ((now() at time zone 'America/Sao_Paulo')::date-e.vencimento) else 0 end as dias_atraso,
 coalesce(e.status not in ('concluido','cancelado')
   and e.vencimento<(now() at time zone 'America/Sao_Paulo')::date,false) as atrasado,
 coalesce(e.status not in ('concluido','cancelado')
   and e.vencimento=(now() at time zone 'America/Sao_Paulo')::date,false) as vencendo_hoje,
 (coalesce(ag.tracking_count,0)=0) as sem_apontamento
from public.eventos e
join public.clientes c on c.id=e.cliente_id
join public.tipos_obrigacao t on t.id=e.tipo_obrigacao_id
join public.profiles p on p.id=e.responsavel_id
left join lateral private.painel_apontamentos_agg(e.id) ag on true
where (select private.current_role()) is not null
and (
 (select private.current_role()) in ('admin','manager')
 or e.responsavel_id=(select auth.uid())
 or exists(select 1 from public.apontamentos ap2 where ap2.evento_id=e.id and ap2.profile_id=(select auth.uid()))
);
revoke all on public.vw_painel_obrigacoes from public,anon,authenticated;
grant select on public.vw_painel_obrigacoes to authenticated;

commit;
