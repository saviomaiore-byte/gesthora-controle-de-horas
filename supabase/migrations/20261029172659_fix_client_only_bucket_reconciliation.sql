-- Um bucket V2 pode ter apenas cliente/empresa, sem projeto. Na sincronizacao
-- de um apontamento aprovado, NULL = NULL nao passa pela guarda e bloqueia
-- a confirmacao de outra atividade do mesmo dia.
do $$
declare
  definition text := pg_get_functiondef('public.checar_acesso_apontamento()'::regprocedure);
  old_condition constant text := 'and new.projeto_id=bucket.projeto_id';
begin
  if (length(definition)-length(replace(definition,old_condition,'')))<>length(old_condition) then
    raise exception 'Trecho esperado da guarda de apontamentos não encontrado uma única vez';
  end if;
  execute replace(definition,old_condition,
    'and new.projeto_id is not distinct from bucket.projeto_id');
end $$;
