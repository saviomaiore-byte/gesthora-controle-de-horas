# Descrição longa do apontamento

Aplicada e verificada no Supabase `SEU-PROJETO` em 06/10/2026.
Versão registrada: `20261006170459_detalhe_do_apontamento`.
Arquivo original `20261006150000_detalhe_do_apontamento.sql` renomeado
para acompanhar o histórico do MCP, preservando o SQL.

`public.apontamentos.detalhe` é text, permite NULL e não possui default.
A constraint `apontamento_detalhe_tamanho` aceita até 2.000 caracteres.
`descricao` continua sendo o título. Não houve atualização dos registros
existentes, alteração de RLS ou mudança nas funções de ingestão.

## Verificação

`supabase/tests/apontamento_detalhe_rollback.sql` passou localmente e no
Supabase. Todas as fixtures são descartadas por BEGIN/ROLLBACK.

- Título curto e detalhe longo são armazenados separadamente.
- Inserção sem detalhe mantém NULL.
- 2.000 caracteres acentuados são aceitos; 2.001 são recusados precisamente
  pela constraint `apontamento_detalhe_tamanho`.
- Captura V1 e confirmação criam apontamento com detalhe NULL.
- Captura V2 cria o apontamento de projeto automaticamente com detalhe NULL.
- Consulta remota confirmou tipo, nulabilidade, ausência de default e constraint.

Os 14 scripts SQL do repositório passaram no PostgreSQL temporário 17.5
em UTF-8. O Supabase usa PostgreSQL 17.6/UTF-8; o teste específico passou
também no estado remoto atual, que contém as etapas de classificação 4/5
ausentes da cadeia local. Não foi feita uma nova auditoria dessas etapas.

A primeira execução local revelou SQL_ASCII no laboratório inicializado
com `--locale=C`: nesse ambiente, os bytes de `á` eram contados separadamente.
Foi confirmado o erro e repetida a suíte com `--encoding=UTF8`, mantendo
a mesma constraint e o mesmo teste de caracteres. Os três executores nativos
passam a configurar explicitamente UTF-8 para reproduzir o Supabase.

Auditoria de segurança antes/depois: nenhum aviso novo. Permanecem os nove
avisos anteriores de funções públicas privilegiadas, o aviso de proteção
contra senhas vazadas e o INFO da tabela privada de controle de cronômetro.
Referências:
[funções privilegiadas](https://supabase.com/docs/guides/database/database-linter?lint=0029_authenticated_security_definer_function_executable),
[senhas](https://supabase.com/docs/guides/auth/password-security#password-strength-and-leaked-password-protection),
[RLS privado](https://supabase.com/docs/guides/database/database-linter?lint=0008_rls_enabled_no_policy).

Frontend, extensão e agente não foram alterados. Salvar/exibir o campo na
interface e transportar a descrição entre registros de cronômetros que
atravessam a meia-noite não foram verificados nesta migração de schema.
