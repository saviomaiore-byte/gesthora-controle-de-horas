# Classificação de contextos — migração 2: aplicar regras pessoais na confirmação

**Aplicada e verificada no Supabase em 06/10/2026.** Versão registrada:
`20261006122847_context_classification_02_apply_rules.sql`.
O arquivo original `20261005203000_context_classification_02_apply_rules.sql`
foi renomeado para acompanhar o histórico gerado pelo MCP, sem alterar seu SQL.
Depende de `20261005200327_context_classification_01_rules_allocations.sql` já
aplicada (está — ver `CONTEXT_CLASSIFICATION_MIGRATION_01.md`).

Implementa a Fase 3 do spec: "adaptar ingestão, confirmação e cálculos de
pendência" — na prática, só a parte de confirmação. Não toca `ingest_activity_day`
nem `allocate_context_time` (ver "Escopo" abaixo). Não inclui a tela de revisão
(Fase 4) nem sugestões determinísticas/IA (Fases 6/7).

## Escopo (decisão tomada com o usuário)

Regra pessoal passa a ser aplicada automaticamente **só** em
`confirm_daily_activity`, e só quando a chamada não informa nenhum destino
(`p_projeto_id`, `p_cliente_id`, `p_empresa_id` todos nulos). `allocate_context_time`
continua exigindo destino explícito por parte — dividir é uma escolha
deliberada do usuário, e uma regra só guarda um destino por `context_key`, não
um por parte de uma divisão.

Não foi necessário mexer em "cálculos de pendência": `detected_seconds -
confirmed_seconds` já é o saldo pendente correto nos dois caminhos
(confirmação única e alocações) desde a migração 1. A leitura de "este
contexto tem regra ativa" também não precisa de função nova — a tela de
revisão (Fase 4) pode consultar `activity_context_rules` direto, já que a
RLS de leitura (`activity_context_rules_read`) já permite ao dono ler as
próprias regras.

## Mudanças

- `private.confirm_daily_activity` (mesma assinatura de 6 parâmetros,
  `create or replace` de verdade, sem overload): quando os três parâmetros de
  destino vêm nulos, busca uma `activity_context_rules` ativa para
  `(profile_id, context_key)`. Se achar, resolve o destino dela via
  `private.resolve_activity_destination` (revalidando acesso e, se for
  projeto, redescobrindo cliente/empresa dele — nunca confia em cópia antiga
  guardada na regra) e marca `last_used_at=now()`.
- **Regra obsoleta não bloqueia a confirmação.** Se o destino da regra não
  resolve mais (projeto arquivado/sem acesso, cliente ou empresa sem acesso),
  a exceção de `resolve_activity_destination` é capturada: a regra é
  desativada (`ativo=false`) e a confirmação segue sem destino (como um
  contexto sem regra nenhuma), conforme o tratamento de erro do spec
  ("Destino removido ou sem acesso invalida a regra... e mantém o tempo
  pendente" — aqui adaptado para "confirma sem destino", já que o usuário
  pediu a confirmação explicitamente).
- Destino explícito sempre ignora qualquer regra existente para aquele
  `context_key` (e não atualiza `last_used_at`) — é o caminho de "o usuário
  escolheu outra coisa desta vez".
- **Bug corrigido na mesma migração, achado durante a revisão, não durante
  execução real:** o branch de reconfirmação por crescimento exigia
  `p_projeto_id is distinct from activity.projeto_id` sem tolerar `null`,
  assimétrico com o tratamento já existente de `p_cliente_id`/`p_empresa_id`
  (que só reclamam quando vêm não-nulos e diferentes). Isso não dava problema
  antes porque nenhum caminho anterior produzia `activity.projeto_id`
  não-nulo a partir de uma chamada com `p_projeto_id` nulo — exatamente o que
  a aplicação automática de regra agora faz. Sem o ajuste, confirmar de novo
  um contexto cujo primeiro `confirm` preencheu o projeto via regra (sem o
  chamador nunca ter passado `p_projeto_id`) quebraria no crescimento
  seguinte com "Destino já definido para este apontamento". Corrigido
  exigindo `p_projeto_id is not null` antes de comparar, igual já era feito
  para cliente/empresa.

**Segundo bug corrigido antes de qualquer execução:** uma regra de projeto
guarda os três campos preenchidos (`projeto_id` + o `cliente_id`/`empresa_id`
que o projeto tinha quando a regra foi salva), mas
`resolve_activity_destination` exige exatamente um destino e rejeita mais de
um não-nulo simultâneo. Repassar as três colunas armazenadas direto quebraria
toda aplicação automática de regra de projeto com "Escolha apenas um
destino". Corrigido reconstruindo o único destino original (projeto se
houver; senão cliente se houver; senão empresa) antes de chamar
`resolve_activity_destination`, que redescobre o resto sozinho.

## Validação

`supabase/tests/context_classification_apply_rules_rollback.sql` foi executado
no PostgreSQL local e no Supabase, no mesmo formato das demais, cobrindo:
regra de projeto preenchendo cliente/empresa e
marcando `last_used_at`; crescimento reconfirmado com sucesso depois de
preenchimento automático (o bug acima, testado diretamente); regra de
cliente-só; ausência de regra preserva o comportamento anterior (interno, sem
destino); destino explícito ignora e não "usa" uma regra existente; regra
cujo projeto foi arquivado não bloqueia a confirmação, é desativada, e cai
para sem destino; isolamento entre contas com o mesmo `context_key`.

O teste e todas as regressões passaram. Para repetir em um banco de testes:

```
psql "$DATABASE_URL" -f supabase/tests/context_classification_apply_rules_rollback.sql
```

### Evidências da execução

- PostgreSQL nativo temporário 17.5: **13/13 scripts SQL passaram**, incluindo
  volume histórico, aplicação de regras, alocações, captura V2, cronômetros,
  RLS, aprovação de gestor e fechamento mensal.
- `run_context_classification_concurrency.mjs`: **4/4 disputas passaram**
  (alocar além do saldo, excluir/realocar, exclusão duplicada e confirmar/dividir).
- Supabase `SEU-PROJETO`: **12/12 scripts SQL passaram após a aplicação**.
  O teste de volume histórico foi mantido somente no laboratório local.
  Todos os scripts remotos usam BEGIN/ROLLBACK; as fixtures foram descartadas.
- Histórico remoto confirma `20261006122847_context_classification_02_apply_rules`.
  Continua existindo uma única assinatura pública de seis parâmetros,
  com três defaults, SECURITY INVOKER, encaminhando à função privada.
  A função privada mantém SECURITY DEFINER e search_path vazio.
  `anon` não executa nenhuma das duas; `authenticated` permanece autorizado.

A primeira execução falhou na fixture de `last_used_at`: o teste esperava NULL,
mas `upsert_context_rule` já marca esse campo, e `now()` é constante na transação.
Agora a preparação administrativa zera o campo antes dos cenários de aplicação
e de escolha explícita; as confirmações continuam sendo feitas com o papel
`authenticated`. Assim se prova tanto a marcação de uso quanto a preservação
do campo quando a regra é ignorada.

Outro erro de preparação foi corrigido: a regra obsoleta agora é criada
enquanto o projeto está disponível, e o projeto é arquivado depois.
A RPC corretamente recusa salvar uma regra nova para um projeto já arquivado.
Essas correções alteraram apenas o teste; **o SQL da migração preparada não
precisou de alterações**.

A implementação segue o escopo descrito acima: regra obsoleta desativada
permite a confirmação solicitada sem destino, como atividade interna aprovada;
esses segundos deixam de estar pendentes. A escolha explícita prevalece, e
uma reconfirmação por crescimento preserva o destino do registro existente.
Esta etapa não confirma atividades durante a ingestão.

Auditoria posterior: nenhum WARN de segurança novo. Permanecem os nove avisos
anteriores de RPCs públicos SECURITY DEFINER e o aviso de proteção contra
senhas vazadas desativada, além dos INFO anteriores (contexto privado de
cronômetro sem policy, seis FKs antigas sem índice e índices sem uso).
Referências de correção:
[RPCs privilegiados](https://supabase.com/docs/guides/database/database-linter?lint=0029_authenticated_security_definer_function_executable),
[senhas](https://supabase.com/docs/guides/auth/password-security#password-strength-and-leaked-password-protection),
[RLS privado](https://supabase.com/docs/guides/database/database-linter?lint=0008_rls_enabled_no_policy),
[FKs](https://supabase.com/docs/guides/database/database-linter?lint=0001_unindexed_foreign_keys),
[índices](https://supabase.com/docs/guides/database/database-linter?lint=0005_unused_index).

Não foram alterados frontend, extensão ou agente. Testes de navegador e
aplicação de regras na interface não foram realizados nesta entrega de banco.

## Limitações

- `activity_context_rules.origem` continua sempre `'usuario'` neste ponto —
  regra determinística/IA (`origem` com outros valores) é Fase 6/7, ainda sem
  nenhum escritor automático.
- Não reaplicar manualmente no banco remoto depois de aplicada pelo Codex.
