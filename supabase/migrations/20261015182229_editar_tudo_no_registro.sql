-- Edição completa do registro, independente da origem da captura.
-- Transforma o texto vivo de public.checar_acesso_apontamento() em vez de
-- reescrevê-lo: a versão em produção contém ramos (can_write_record e
-- can_edit_activity_record) que não existem em nenhum arquivo do repositório,
-- e recriá-la a partir do arquivo os apagaria. Cada troca é verificada.
do $mig$
declare
  src text;
  novo text;
  qtd int;
  alvo_a text := $a$'hora_inicio','hora_fim','horas_gastas','empresa_id','cliente_id','tipo','projeto_id'$a$;
  troca_a text := $a$'hora_inicio','hora_fim','horas_gastas','empresa_id','cliente_id','tipo','projeto_id','descricao','detalhe','data'$a$;
  alvo_b text := $b$    if new.horas_gastas is distinct from old.horas_gastas then raise exception 'A duração total não pode mudar; apenas o horário'; end if;$b$;
  troca_b text := $b$    if new.horas_gastas is null or new.horas_gastas<=0 then raise exception 'Informe uma duração maior que zero'; end if;
    if nullif(trim(new.descricao),'') is null then raise exception 'Informe a atividade'; end if;$b$;
  alvo_c text := $c$row(new.projeto_id,new.data,new.modo,new.status,new.approval_status,new.horas_gastas,new.descricao)
       is distinct from row(old.projeto_id,old.data,old.modo,old.status,old.approval_status,old.horas_gastas,old.descricao)$c$;
  troca_c text := $c$row(new.modo,new.status,new.approval_status)
       is distinct from row(old.modo,old.status,old.approval_status)$c$;
begin
  select p.prosrc into src from pg_proc p
    join pg_namespace ns on ns.oid = p.pronamespace
   where ns.nspname = 'public' and p.proname = 'checar_acesso_apontamento';
  if src is null then raise exception 'Função checar_acesso_apontamento não encontrada'; end if;

  -- A) a exceção do titular passa a aceitar atividade, descrição e data.
  qtd := (length(src) - length(replace(src, alvo_a, ''))) / length(alvo_a);
  if qtd <> 2 then raise exception 'Esperava 2 ocorrências da exceção do titular, achei %', qtd; end if;
  novo := replace(src, alvo_a, troca_a);

  -- B) a duração deixa de ser imutável; vale qualquer valor positivo.
  qtd := (length(novo) - length(replace(novo, alvo_b, ''))) / length(alvo_b);
  if qtd <> 1 then raise exception 'Esperava 1 trava de duração, achei %', qtd; end if;
  novo := replace(novo, alvo_b, troca_b);

  -- C) o registro derivado de bucket volta a ser editável; só modo, status e
  --    approval_status continuam reservados ao sincronizador.
  qtd := (length(novo) - length(replace(novo, alvo_c, ''))) / length(alvo_c);
  if qtd <> 1 then raise exception 'Esperava 1 guarda de bucket, achei %', qtd; end if;
  novo := replace(novo, alvo_c, troca_c);

  execute format(
    'create or replace function public.checar_acesso_apontamento() returns trigger language plpgsql security invoker set search_path to '''' as $guard$%s$guard$',
    novo);
end
$mig$;
