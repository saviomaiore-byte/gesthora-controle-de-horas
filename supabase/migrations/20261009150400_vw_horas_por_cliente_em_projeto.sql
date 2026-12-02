begin;

create view public.vw_horas_por_cliente_em_projeto
with (security_invoker=true)
as
select
 p.id as projeto_id,
 p.nome as projeto_nome,
 c.id as cliente_id,
 c.nome as cliente_nome,
 sum(a.horas_gastas) as total_horas
from public.apontamentos a
join public.projetos p on p.id=a.projeto_id
join public.clientes c on c.id=a.cliente_id
where a.status='finalizado'
  and exists (
   select 1
   from public.projeto_clientes pc
   where pc.projeto_id=p.id
     and pc.cliente_id=c.id
  )
group by p.id,p.nome,c.id,c.nome;

revoke all on public.vw_horas_por_cliente_em_projeto
from public,anon,authenticated;

grant select on public.vw_horas_por_cliente_em_projeto
to authenticated;

commit;
