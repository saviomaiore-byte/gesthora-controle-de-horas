# Classificação de contextos — migração 1: regras pessoais e alocações

**Aplicada e verificada em 05/10/2026**, no Supabase `SEU-PROJETO`.
Versão real: `20261005200327_context_classification_01_rules_allocations.sql`.
O arquivo anterior `20261005192000_...` foi renomeado para coincidir com o histórico
gerado pelo Supabase MCP. Não reaplicar usando o nome antigo.
Depende de `20261005185152_private_projects_03_segments.sql` já estar
aplicada antes desta — esta migração faz `create or replace` sobre a versão V2-aware
de `confirm_daily_activity` daquela migração e preserva seus guardas (lock consultivo,
checagem "dia já usa captura V2") sem alteração.

Implementa a Fase 2 de
`docs/superpowers/specs/2026-10-05-classificacao-contextos-clientes-projetos-design.md`:
"criar regras pessoais e alocações com políticas de acesso". Não inclui a Fase 3
(ingestão/sugestões automáticas consultando as regras) nem a tela de revisão — as
regras hoje são gravadas e lidas, mas nada as aplica automaticamente ainda.

## Descoberta que mudou o desenho original

`clientes` e `empresas` são cadastros pessoais **independentes** (confirmado em
`docs/superpowers/plans/2026-10-02-clientes-e-empresas-por-usuario.md`): não existe
`clientes.empresa_id`. A hierarquia "projeto > cliente > empresa" do spec só é real
no sentido de que `projetos` já guarda `cliente_id` **e** `empresa_id` diretamente
(adicionados em `private_projects_01`); não há dedução cliente→empresa. Por isso:

- Escolher um **projeto** preenche `cliente_id` e `empresa_id` a partir das colunas
  do próprio projeto.
- Escolher um **cliente** sem projeto preenche só o cliente (`tipo='projeto'`,
  `empresa_id` fica nulo).
- Escolher uma **empresa** sem cliente é o único jeito de marcar algo como
  "interno, mas desta empresa" (`tipo='interno'`).

Também descobri que `confirm_daily_activity`, mesmo depois de `empresa_id` existir em
`apontamentos` desde 2026-10-02, nunca aceitou confirmar direto para cliente-só ou
empresa-só — só para projeto. Essa lacuna foi corrigida nesta mesma migração, a pedido,
junto com as tabelas novas.

## Mudanças

- `private.activity_destination` (tipo composto) e
  `private.resolve_activity_destination(projeto,cliente,empresa)`: valida que no
  máximo um destino foi escolhido, confere acesso (`can_read_project` /
  `can_read_client` / `can_read_empresa`) e deriva `cliente_id`/`empresa_id`/`tipo`.
  Compartilhado por todas as funções abaixo para não duplicar essa lógica.
- `public.activity_context_rules`: regra pessoal por `profile_id`+`context_key`
  (projeto/cliente/empresa, tipo, origem, ativo, datas). RLS só leitura do próprio
  dono; escrita apenas via `upsert_context_rule`/`deactivate_context_rule`
  (mesmo padrão de `activity_daily`: sem grant de insert/update direto).
- `public.activity_allocations`: uma linha por alocação (segundos, descrição,
  `apontamento_id` único). FK composta para `activity_daily(profile_id,day,
  context_key)`. RLS só leitura do próprio dono.
- `public.allocate_context_time(day,context_key,allocations jsonb)`: transacional,
  tranca a linha de `activity_daily`, calcula o saldo pendente
  (`detected_seconds - already_allocated`), rejeita se a soma pedida exceder o
  saldo, cria um apontamento aprovado por alocação e devolve os ids das
  alocações criadas (não os ids dos apontamentos). Recusa um contexto que já
  usa o caminho de apontamento único (`activity_daily.apontamento_id`) ou que
  já está em dia de captura V2.
- `public.delete_activity_allocation(id)`: remove a alocação e o apontamento
  associado, devolve os segundos ao saldo pendente (`confirmed_seconds -=
  segundos`).
- `public.confirm_daily_activity`: ganhou `p_cliente_id`/`p_empresa_id`
  (default null, compatível com a única chamada existente em
  `ReviewSuggestions.tsx`, que só passa `p_projeto_id`). Recusa se mais de um
  destino for passado, e recusa se o contexto já tiver alocações (os dois
  caminhos não se misturam no mesmo contexto). Todo o resto da função —
  lock consultivo e checagem de captura V2 — foi preservado. A reconfirmação
  por crescimento foi ajustada para aceitar o mesmo cliente/empresa explícito,
  mantendo o ID oficial e impedindo troca do destino já registrado.

## Compatibilidade

- Assinatura antiga de `confirm_daily_activity(day,context_key,title,projeto_id)`
  continua funcionando sem mudança no frontend: os dois parâmetros novos têm
  default `null`.
- Nenhuma tabela existente perdeu coluna; `activity_daily.apontamento_id` e
  `.projeto_id` continuam sendo o caminho de apontamento único, agora mutuamente
  exclusivo com `activity_allocations` por `context_key`.
- Não mexe em `ingest_activity_day` nem nas tabelas do pipeline V2 (segments).

## Validação executada

**Nenhuma execução real foi possível neste ambiente**: Docker Desktop não estava
rodando (sem daemon), não há `psql` instalado, e não existe um laboratório PGlite
já configurado neste repositório (ao contrário das migrações de `private_projects`,
cujos `PROJECTS_MIGRATION_0N.md` mencionam um laboratório PGlite que não está
commitado aqui). Dado isso:

- Revisei o SQL manualmente, linha por linha, contra o schema atual (lido
  diretamente dos arquivos de migração, não de memória) e contra os triggers
  existentes (`checar_acesso_apontamento`, `checar_empresa_apontamento`,
  `trg_reconcile_after_timer`) para confirmar que meus inserts em
  `apontamentos` não violam nenhuma constraint nem disparam comportamento
  inesperado desses triggers.
- Escrevi `supabase/tests/context_classification_rollback.sql` no mesmo formato
  dos demais rollback scripts do projeto (`do $test$ ... rollback;`), cobrindo:
  regra de projeto preenchendo cliente/empresa; regra só-cliente e só-empresa;
  regra para projeto/destino alheio rejeitada; dois destinos na mesma regra
  rejeitados; RLS entre dois usuários (regras e alocações); confirmação direta
  para cliente-só e para empresa-só; confirmação para empresa alheia rejeitada;
  divisão parcial e total de um contexto; divisão excedendo o saldo pendente
  rejeitada; exclusão de alocação devolvendo o saldo; contexto já dividido não
  aceita confirmação única e vice-versa.
- **Este script ainda não foi executado.** Antes de aplicar esta migração,
  rode-o (veja "Reexecutar os testes") e confirme que termina em
  `PASS context classification: ...` sem nenhum `FAIL`.
- Antes de aplicar, confirme também que `20261005181213_private_projects_03_segments.sql`
  já foi aplicada nesse mesmo banco — esta migração assume sua versão de
  `confirm_daily_activity`/`ingest_activity_day` como base e vai falhar (ou
  pior, aplicar sobre a versão errada) se a ordem for invertida.

## Bug encontrado e corrigido após a migração 03 ser reescrita (185152) e a 04 (timers) ser aplicada

A 03 foi reaplicada com outro timestamp/arquivo (`20261005185152` +
`20261005185541_segment_indexes`) e a 04 (`20261005193354_private_projects_04_timers.sql`)
chegou depois do que eu havia revisado. Reconferi `confirm_daily_activity` e
`checar_acesso_apontamento` linha a linha contra as versões finais: a lógica
que eu preservei bate exatamente, e nenhuma trigger/constraint nova da 04
(`timer_session_id`, `timer_seconds`, os dois guards novos) rejeita ou altera
as linhas que minhas funções inserem (`modo='manual'`, sem `timer_session_id`).

Mas encontrei um bug real meu nessa reconferência: `create or replace function
public.confirm_daily_activity(...)` com os 3 parâmetros novos (`p_cliente_id`,
`p_empresa_id`, mais o `p_projeto_id` já existente) **não substitui** a função
de 4 parâmetros — Postgres só reaproveita o `create or replace` quando a lista
de parâmetros é idêntica. Como escrevi, isso criava uma **segunda função
sobrecarregada**, deixando viva a versão antiga de 4 parâmetros (sem o guard
de alocações, sem cliente/empresa) ao lado da nova. Qualquer chamada com a
assinatura antiga continuaria batendo na versão velha — e PostgREST lida mal
com overloads ambíguos nesse cenário.

Corrigido adicionando `drop function if exists
public.confirm_daily_activity(date,text,text,uuid);` antes do `create or
replace` na própria migração.

Confirmado em 2026-10-05: esta migração ainda não tinha sido aplicada quando
o bug foi encontrado, então o `drop function` já está dentro do arquivo e não
é preciso nenhuma migração de correção à parte.

## Limitações e avisos existentes

- Verificação real concluída: 12 testes SQL locais em PostgreSQL 17.5,
  11 testes SQL no Supabase aplicado, quatro cenários de concorrência e
  91 testes do aplicativo passaram. As fixtures remotas foram revertidas.
- `activity_context_rules` ainda não é consultada por `ingest_activity_day` nem
  por nenhuma tela — ela só grava e serve leitura. A aplicação automática é a
  Fase 3/6 do spec.
- Não reaplicar manualmente no banco remoto depois de aplicada pelo Codex.

## Reexecutar os testes

```
psql "$DATABASE_URL" -f supabase/tests/context_classification_rollback.sql
```

Use uma conexão de banco de teste/local. O script sempre termina em
`rollback;` — nenhuma fixture persiste — mas confirme que não é o banco de
produção antes de rodar.

## Correções e verificação da aplicação

Antes da aplicação, o teste usava um minuto futuro e falhava em `ingest_activity_day`.
A fixture agora usa ontem às 10h no fuso de São Paulo, sem afrouxar a validação
do servidor. A correção anterior do DROP da assinatura de quatro parâmetros
foi preservada. A função pública tem uma única assinatura de seis parâmetros,
com três defaults; chamadas antigas com três/quatro parâmetros seguem válidas.
O cache de schema do PostgREST foi notificado após a migração.

O novo teste reproduziu também a recusa indevida da reconfirmação para o mesmo
cliente explícito; corrigida sem permitir alteração do destino. Foram conferidos
isolamento das regras/alocações, saldo parcial, excesso de duração, devolução
do saldo, bloqueio de mistura entre confirmação única e divisão e compatibilidade
com captura V2/cronômetros das quatro migrações de projetos.

Todas as novas funções públicas são SECURITY INVOKER, com writers privados
SECURITY DEFINER que verificam conta ativa e propriedade. Privilégios são
explicitamente restritos a authenticated; anon/PUBLIC não podem executar.
RLS ativo nas duas tabelas, sem escrita direta pelo cliente. Índices cobrem
os relacionamentos novos de regras por projeto, cliente e empresa.

A exclusão de alocação adquire o bloqueio da conta antes de qualquer bloqueio
de linha. Confere o registro oficial antes de remover os dois e devolver segundos,
sem liberar saldo se o apontamento não puder ser excluído. Os registros derivados
de alocações não podem ser reabertos ou ter sua duração/destino alterados em
separado. Segundos aceitam no máximo três casas decimais, sem arredondamentos
independentes nem tolerância que exceda o saldo. Projetos arquivados não aceitam
novos destinos.

`supabase/tests/run_context_classification_concurrency.mjs` aplica a classificação
depois das quatro migrações de projetos, reproduzindo a ordem efetiva do remoto.
Além dos 12 scripts SQL, testa quatro disputas com três conexões reais:

- alocar 80 de 120 segundos e recusar uma segunda alocação concorrente de 60;
- excluir e realocar o saldo liberado sem deadlock;
- duas exclusões do mesmo ID devolvendo o saldo apenas uma vez;
- confirmar um apontamento único e impedir divisão concorrente do mesmo contexto.

O laboratório usa dependências já instaladas em TEMP:
`embedded-postgres@17.5.0-beta.15` e `pg@8.16.3`. Argumentos: caminho absoluto
do repositório e caminho do laboratório TEMP. Não altera dependências do aplicativo.
O PostgreSQL local fica em 127.0.0.1:55437 e é encerrado ao fim. O executor de
cronômetros também foi atualizado para incluir classificação na cadeia padrão.

Os 11 scripts remotos passaram com BEGIN/ROLLBACK: access, activity_segments,
capture, context_classification, integrity, monthly_closure, private_projects,
project_covers, project_timers, review e tool_contexts. O teste de volume histórico
foi mantido apenas no laboratório. Regras e alocações permaneciam vazias após
a verificação, sem fixtures remotas. Não foi alterado o frontend ou o agente.

Auditoria: nenhum WARN novo; o número de RPCs públicos privilegiados antigos
caiu de dez para nove ao mover a confirmação estendida para o worker privado.
Continuam avisos anteriores de senhas vazadas desativadas e seis FKs antigas
sem índice, além de INFO de índices sem uso e do contexto privado de timer
com RLS sem policy, intencionalmente inacessível ao cliente:
[RPCs privilegiados](https://supabase.com/docs/guides/database/database-linter?lint=0029_authenticated_security_definer_function_executable),
[senhas](https://supabase.com/docs/guides/auth/password-security#password-strength-and-leaked-password-protection),
[FKs](https://supabase.com/docs/guides/database/database-linter?lint=0001_unindexed_foreign_keys),
[índices](https://supabase.com/docs/guides/database/database-linter?lint=0005_unused_index),
[RLS privado](https://supabase.com/docs/guides/database/database-linter?lint=0008_rls_enabled_no_policy).

As quatro falhas anteriormente registradas nas entregas de projetos foram
resolvidas. A cadeia local completa e a aplicada no Supabase agora passam.
Esta entrega continua sendo a base de dados da Fase 2: aplicar regras
automaticamente e construir a revisão/divisão na interface são fases posteriores.
