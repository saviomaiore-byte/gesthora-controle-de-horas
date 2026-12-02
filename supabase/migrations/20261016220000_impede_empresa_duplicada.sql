begin;

-- Sem índice único em nome, qualquer pessoa que clicasse em "Nova empresa"
-- com o mesmo nome criava uma linha nova em vez de reaproveitar a existente.
-- Hoje apareceram 3 linhas "Empresa Exemplo": a original (em uso desde
-- 02/10) e duas criadas no mesmo dia por usuários diferentes (helen,
-- atendimento) — e essas duas já têm projeto real criado por baixo. Isso
-- quebra a leitura de clientes por empresa — gente da mesma empresa cairia
-- em linhas diferentes e deixaria de se enxergar.
do $mig$
declare canonica uuid; duplicada record;
begin
 select id into canonica from public.empresas where nome ilike 'Empresa Exemplo' order by created_at limit 1;
 for duplicada in
  select id from public.empresas where nome ilike 'Empresa Exemplo' and id<>canonica
 loop
  update public.apontamentos set empresa_id=canonica where empresa_id=duplicada.id;
  update public.projetos set empresa_id=canonica where empresa_id=duplicada.id;
  update public.activity_context_rules set empresa_id=canonica where empresa_id=duplicada.id;
  update public.activity_capture_splits set empresa_id=canonica where empresa_id=duplicada.id;
  update public.activity_capture_segments set review_empresa_id=canonica where review_empresa_id=duplicada.id;
  update public.project_activity_buckets set review_empresa_id=canonica where review_empresa_id=duplicada.id;
  update public.profiles set empresa_id=canonica where empresa_id=duplicada.id;
  delete from public.empresas where id=duplicada.id;
 end loop;
end
$mig$;

create unique index empresas_nome_uidx on public.empresas(lower(btrim(nome)));

commit;
