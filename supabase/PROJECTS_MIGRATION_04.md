# Migração 4 — sessões de cronômetro de projeto

Aplicada em 05/10/2026 no projeto Supabase `SEU-PROJETO`:
`20261005193354_private_projects_04_timers.sql`. Depende da migração 3 e de seu
complemento de índices. Não reaplicar o SQL diretamente no mesmo banco.

## Resultado e contrato

- `apontamentos.timer_session_id` agrupa os registros diários da mesma execução.
- `timer_seconds numeric(18,6)` guarda os segundos exatos por registro. A soma
  deles coincide exatamente com o intervalo entre início e fim da sessão.
  `horas_gastas` mantém a precisão e o significado existentes; para conferir
  segundos exatos, usar `timer_seconds`, sem reconverter horas arredondadas.
- `project_timer_sessions` registra titular, projeto, registro original, início,
  fim, duração total e resultado salvo. Leitura restrita ao titular ativo;
  nenhuma escrita direta pelo cliente.
- `stop_project_timer(p_entry_id uuid)` devolve JSON com `timer_session_id`,
  `entry_ids`, `started_at`, `stopped_at` e `total_seconds`. A primeira execução
  finaliza e salva o resultado; retry e duplo clique devolvem esse mesmo JSON.
  A sessão é encontrada pelo registro original ou por um de seus registros
  diários. Outra conta não consegue parar nem ler a sessão.
- O início continua pelo INSERT existente em `apontamentos`; o servidor atribui
  a sessão quando o cronômetro pertence a um projeto. Não criar outra sessão no
  frontend nem reutilizar IDs aleatórios para tentar contornar a unicidade.
- O índice real vigente é `idx_apontamento_unico_aberto`, que substituiu
  `idx_apontamento_unico_em_andamento` na migração de integridade anterior e
  inclui estados `em_andamento` e `pausado`. Ele foi preservado, sem segundo
  cronômetro silencioso. Uma tentativa concorrente falha e desfaz sua sessão.

O contrato público de `finalizar_apontamento(apontamento_id uuid) returns
public.apontamentos` foi preservado. Cronômetros sem projeto seguem o fluxo
anterior; cronômetros de projeto delegam à parada idempotente e devolvem o
registro solicitado. A interface atual em `src/RecordsContent.tsx` já chama essa
RPC. Um cronômetro de projeto que tenha sido iniciado antes desta migração,
sem sessão, recebe uma sessão na primeira parada pela RPC.

## Meia-noite, transação e proteção

Os cortes usam as meias-noites civis de `America/Sao_Paulo`, convertidas para
instantes, e intervalos `[início, fim)`. O registro original mantém seu ID e
representa a primeira parte; as seguintes recebem IDs novos e a mesma sessão.
Nenhum registro de duração zero é criado. Todos os cortes, a reconciliação da
captura e o resultado salvo pertencem à mesma transação.

A parada trava primeiro a conta pelo mesmo advisory lock usado na captura V1/V2
e depois o registro/sessão. O fim é obtido do relógio do servidor depois de
adquirir o bloqueio. Isso não perde o tempo em que a chamada estava aguardando.

Uma capacidade privada e temporária autoriza os cortes. O cliente não pode
forjá-la com variáveis de sessão, alterar os intervalos/identidades finalizados,
transferir a sessão ou apagar suas partes. Edição de aprovação e o caminho de
revisão de gestor continuam sujeitos às regras anteriores; as regressões de
aprovação passaram. Essa proteção também impede parada direta por UPDATE que
contornaria a divisão diária e o resultado salvo.

Início bloqueia o projeto correspondente. Conclusão/arquivamento usam a mesma
serialização por titular e levantam:
`Pare o cronômetro em andamento antes de concluir ou arquivar este projeto`.
Projeto concluído ou arquivado não aceita início novo. Nenhuma dessas operações
encerra o cronômetro automaticamente.

## Precedência sobre captura e sugestões

A reconciliação V2 da migração 3 já subtrai todos os intervalos `ponto` do usuário,
inclusive os finalizados. Ao dividir o cronômetro, as partes adjacentes preservam
o mesmo intervalo total. Lotes offline recebidos depois da parada encontram esse
histórico e também são descontados, independentemente do agente.

`project_activity_review` é uma view `security_invoker` apenas dos buckets fora
de projeto com `accounted_seconds > 0`. Ela oferece a fonte de revisão V2;
nenhuma sugestão deve ser montada a partir de `raw_active_seconds`. Períodos de
projeto são oficiais automaticamente e também usam os segundos contabilizados.

A captura V1 antiga não informa onde, dentro do minuto, ficaram os segundos
ativos. O wrapper de `ingest_activity_day` valida o lote completo pelo código
existente e depois exclui qualquer minuto que coincida com timer. É uma regra
conservadora: não estimar segundos livres nem inventar distribuição uniforme.
O registro diário agregado conserva a chave e a normalização existentes.

Ao criar/alterar um intervalo manual, os agregados V1 ainda não confirmados
que o intersectem são retirados da revisão, pois seu intervalo exato não pode
ser recuperado da antiga agregação. Sugestões antigas por minuto também são
excluídas e novos INSERTs sobrepostos são descartados pelo servidor. A RPC de
confirmação antiga agora obtém o bloqueio da conta antes do bloqueio da sugestão,
evitando inversão de bloqueios com o início de timer.

Se o intervalo já tiver sido confirmado pela fonte antiga, o banco exige sua
correção explícita antes de aceitar um timer retroativo sobreposto. Não altera
registros aprovados antigos arbitrariamente nem aceita a duplicação. A captura
V2 permite o desconto preciso sem esse problema, preservando sua evidência bruta.

Antes de aplicar, o remoto tinha zero timers de projeto abertos e zero sugestões
ou agregados V1 pendentes sobrepostos a timers. Não houve backfill desses dados.
Pausa manual com retomada não foi criada: uma sessão contínua não consegue
representar pausas corretamente. O produto atual não oferece essa ação; uma
futura implementação deve persistir os intervalos de execução separados.
Cronômetros antigos sem projeto conservam o comportamento anterior.

## Verificação executada

Antes do código, o novo teste falhou com `FAIL project timer RPC missing`.

Depois, na cadeia das migrações aplicadas:

- 11 scripts SQL com rollback passaram em PGlite e em PostgreSQL nativo 17.5,
  incluindo o teste de volume histórico da etapa 3.
- Atravessamento de meia-noite com início `23:59:37.123456`: primeira parte
  de `22.876544` segundos, segunda parte começa exatamente à meia-noite,
  soma exata de todas as partes e nenhum segundo duplicado/perdido.
- Duplo start, duplo stop, tentativa de outro dono, leitura da sessão alheia,
  proteção de resultado/intervalos, bloqueio de conclusão/arquivamento,
  compatibilidade sem projeto, sugestões antigas e lote offline sobreposto.
- Cinco disputas em PostgreSQL nativo, com três conexões e observação real
  de espera por bloqueio: start/start; stop/stop; start/conclusão;
  stop/captura offline; conclusão/start. Todas passaram.
- 91 testes do aplicativo passaram.
- Após aplicar no Supabase, 10 scripts SQL com rollback passaram:
  `access`, `activity_segments`, `capture`, `integrity`, `monthly_closure`,
  `private_projects`, `project_covers`, `project_timers`, `review`, `tool_contexts`.
  O teste de volume e as disputas concorrentes permaneceram no laboratório.
- Conferidos remotamente: RLS da tabela pública, RPC e view invoker,
  ausência de EXECUTE anônimo e de escrita direta de sessões, índice de um
  registro aberto intacto. Sessões e contexto privado continuaram vazios;
  nenhuma fixture remota foi preservada.

Dois testes anteriores foram adaptados sem reduzir a exigência: a fixture V2
de parada direta com fim histórico usa um timer antigo sem projeto para seguir
validando a restauração da cauda; a integridade compara a duração de sessão
ao intervalo real do servidor, incluindo o tempo efetivo de parada.

## Suíte local combinada e trabalho paralelo

A migração não aplicada `20261005192000_context_classification_01_rules_allocations.sql`
foi preservada. A execução local combinada tem 12 scripts: 8 passaram e 4 falharam.
O teste de cronômetros e as regressões de captura V2 passaram nessa composição.

Falhas de outro trabalho, também registradas na etapa 3:

- `context_classification_rollback.sql`: `Lote contém contexto inválido`.
- `private_projects_rollback.sql`, `review_rollback.sql`,
  `tool_contexts_rollback.sql`: chamada `confirm_daily_activity` ambígua porque
  coexistem a assinatura antiga de quatro parâmetros e a nova de seis com
  parâmetros opcionais.

A cadeia aplicada no Supabase não contém essa migração paralela. Resolver seu
contrato RPC e a fixture de contexto antes de aplicá-la; não declarar a árvore
local combinada inteiramente verde. O teste `--combined` relata essas falhas e
termina com código diferente de zero.

## Auditoria e execução posterior

Nenhum aviso WARN novo na segurança. Permanecem os dez RPCs antigos privilegiados
e a proteção de senhas vazadas desativada:
[RPCs privilegiados](https://supabase.com/docs/guides/database/database-linter?lint=0029_authenticated_security_definer_function_executable),
[proteção de senhas](https://supabase.com/docs/guides/auth/password-security#password-strength-and-leaked-password-protection).

Há um INFO novo de RLS sem policy no contexto privado de escrita. É intencional:
tabela não exposta, sem qualquer privilégio ao cliente, usada apenas pelos
triggers/worker privilegiados. Sem policy, o acesso comum fica negado:
[RLS sem policy](https://supabase.com/docs/guides/database/database-linter?lint=0008_rls_enabled_no_policy).
Não adicionar uma policy permissiva para silenciar esse INFO.

Todos os novos relacionamentos têm índices. Os seis avisos de FKs sem índice
permanecem em tabelas anteriores, e há INFO de índices ainda sem uso registrado:
[FKs](https://supabase.com/docs/guides/database/database-linter?lint=0001_unindexed_foreign_keys),
[índices sem uso](https://supabase.com/docs/guides/database/database-linter?lint=0005_unused_index).

As RPCs novas usam invoker público e worker privado com verificação de titular,
conta ativa, permissões restritas e search_path vazio, conforme a
[documentação oficial](https://supabase.com/docs/guides/database/functions).
Changelog oficial verificado; esta migração não introduz índices GiST em float,
ltree, cifragem PGP antiga ou operadores personalizados afetados pelo
[aviso de atualização do PostgreSQL](https://supabase.com/changelog/postgres-15-19-17-11-breaking-changes).

Para reproduzir concorrência, usar `supabase/tests/run_project_timers_concurrency.mjs`
com dois argumentos: caminho do repositório e caminho de um laboratório TEMP com
`embedded-postgres@17.5.0-beta.15` e `pg@8.16.3`. O script lê o bootstrap do teste
de concorrência V2, inicia banco em 127.0.0.1:55437 e o encerra no finally.
Adicionar `--combined` para auditar também a migração paralela não aplicada.
Não foram adicionadas dependências ao aplicativo. Docker não estava disponível;
o PostgreSQL portátil substituiu essa dependência nos testes.

As quatro migrações do banco estão entregues. Ainda é necessário integrar a tela
de projetos, os totais/revisão V2 e o envio de segmentos/escopo pelo agente no
trabalho de aplicação. Não houve alteração de interface nem build nesta etapa.

## Atualização posterior — classificação aplicada

Em 05/10/2026, a classificação foi corrigida e aplicada como
20261005200327_context_classification_01_rules_allocations.sql.
As quatro falhas de integração descritas acima foram resolvidas: os 12 scripts
SQL locais e os 11 remotos passaram. Detalhes e limites atuais em
CONTEXT_CLASSIFICATION_MIGRATION_01.md. O relato anterior permanece como
histórico da verificação no momento desta entrega.

