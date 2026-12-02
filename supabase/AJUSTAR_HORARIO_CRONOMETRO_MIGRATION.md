# Ajustar horário de cronômetro

**Aplicada e verificada no Supabase em 06/10/2026**, projeto
`SEU-PROJETO`. Versão registrada:
`20261006180726_ajustar_horario_cronometro`.
Arquivo original `20261006180000_ajustar_horario_cronometro.sql` renomeado
para acompanhar o histórico gerado pelo MCP.

## Escopo

RPC `public.ajustar_horario_cronometro(uuid,timestamptz,timestamptz)` para
ajustar uma sessão finalizada com um único apontamento. Na mesma transação,
atualiza o intervalo/duração da sessão, o recibo em `result` e o apontamento.
O guard existente calcula `timer_seconds` com o novo intervalo e permanece intacto.
`descricao`, `detalhe`, destino, titular e aprovação não são alterados.

O ajuste usa a capacidade privada de escrita e a remove ao final. Erros
desfazem a sessão, o apontamento e a capacidade de forma transacional.
As regras existentes de aprovação continuam valendo: registros enviados são
bloqueados; a duração de um aprovado não pode ser alterada por este caminho.
Não foi afrouxado `checar_acesso_apontamento`.

## Correções antes da aplicação

Dois problemas da migração preparada foram reproduzidos antes das correções:

- A função bloqueava a linha de apontamento antes de adquirir o bloqueio da
  conta no gatilho de UPDATE. Captura e Parar cronômetro fazem o contrário,
  permitindo travamento. A RPC agora adquire o mesmo bloqueio da conta antes
  do SELECT FOR UPDATE. Um teste com três conexões demonstrou a inversão
  original e confirmou a ordem corrigida.
- Uma sessão única aceitava um novo intervalo atravessando a meia-noite,
  criando um registro para vários dias sem redistribuição. Agora esse ajuste
  também é recusado no fuso America/Sao_Paulo. O fim é exclusivo; terminar
  exatamente à meia-noite continua permitido. Sessões já divididas seguem
  recusadas, como solicitado.

Não foram alterados os guards de sessão ou de exclusão.

## Validação local

- 15/15 scripts SQL passaram no PostgreSQL temporário 17.5 em UTF-8.
- 5/5 disputas existentes de cronômetros passaram: duplo início, duplo fim,
  iniciar/concluir, parar/captura offline, concluir/iniciar.
- 2/2 disputas novas passaram: bloqueio da conta antes da linha e ajuste
  concorrente com captura offline usando o intervalo manual corrigido.

`supabase/tests/ajustar_horario_cronometro_rollback.sql` cobre os seis casos
solicitados: ajuste do próprio registro; UPDATE direto recusado; intervalo
inválido; outro titular recusado; cronômetro em andamento recusado; DELETE
direto recusado. Cobre também recibo coerente e retry de Parar, segundos/data,
descrição preservada, sessão dividida, novo intervalo atravessando dias,
rejeição atômica, ausência de capacidade residual e acesso anônimo recusado.

Captura de 20 minutos, com cronômetro de 10 minutos: 10 minutos automáticos.
Após ajustar o cronômetro para 3 minutos: 17 minutos automáticos, sem alterar
a evidência bruta. A mesma correção passou com lote offline concorrente.

O laboratório possui apenas a cadeia de migrações disponível no repositório;
as etapas remotas de exclusão de confirmações/apontamentos/sessões de
cronômetro foram feitas anteriormente por outro fluxo. Não foram reimplementadas
ou auditadas nesta entrega; o guard remoto de DELETE continua recusando
exclusão direta sem sua capacidade interna.

## Validação após aplicação

Três scripts SQL passaram no Supabase atual, com todas as fixtures descartadas:
`ajustar_horario_cronometro_rollback.sql`, `project_timers_rollback.sql` e
`activity_segments_rollback.sql`. Incluem os seis cenários solicitados,
captura sobreposta/offline, segundos por dia e idempotência de Parar.

As definições remotas de `private.guard_project_timer_entry` e
`public.checar_acesso_apontamento` foram comparadas antes/depois e permaneceram
idênticas. A RPC tem search_path vazio, permite execução por authenticated e
nega anon. A tabela privada de contexto permanece inacessível ao cliente.
O cache de schema da API recebeu a notificação de atualização.

A revisão independente não encontrou bloqueios importantes/críticos.
Casos adicionais sem teste específico: usuário inativo, parâmetros
nulos/infinito, fim exatamente à meia-noite e ajustes de enviados/aprovados.
As verificações correspondentes do servidor foram preservadas; não se
afirma que esses casos foram executados nesta entrega.

### Auditoria

A função pública SECURITY DEFINER foi mantida como solicitada. Isso gerou
um novo aviso `authenticated_security_definer_function_executable`: a lista
passou de nove para dez RPCs públicas privilegiadas. O aviso é esperado para
este desenho; a RPC verifica conta ativa/titular e restringe escrita ao próprio
registro finalizado, sem expor a capacidade privada. Nenhuma outra mudança
nos avisos de segurança foi observada. Referência:
[função pública privilegiada](https://supabase.com/docs/guides/database/database-linter?lint=0029_authenticated_security_definer_function_executable).

Continuam os avisos anteriores de proteção contra senhas vazadas desativada
e de RLS sem policy na tabela privada de contexto, sem exposição ao cliente.

Os executores usam o laboratório TEMP com versões já fixadas de
embedded-postgres/pg. Não alteram dependências do aplicativo nem dados remotos.
Os scripts de teste SQL descartam suas fixtures por BEGIN/ROLLBACK.

Frontend, extensão e agente não foram alterados nesta entrega. O teste no
navegador com conta real não faz parte destas verificações de banco.
