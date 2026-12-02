begin;

-- Segundo campo de texto do lançamento: `descricao` continua sendo o título
-- curto que aparece nas listas e que a coleta automática preenche com o
-- review_label; `detalhe` guarda a explicação longa que a pessoa escreve.
--
-- Nullable e sem constraint nova: registros existentes e a ingestão automática
-- não conhecem este campo e não podem ser obrigados a preenchê-lo.
alter table public.apontamentos add column detalhe text;

alter table public.apontamentos add constraint apontamento_detalhe_tamanho
 check(detalhe is null or length(detalhe) <= 2000);

commit;
