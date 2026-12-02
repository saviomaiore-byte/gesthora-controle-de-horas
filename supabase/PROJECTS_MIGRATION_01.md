# Projetos privados — migração 1 de 4

Aplicada em 05/10/2026 ao projeto Supabase `SEU-PROJETO` (Hour Counter - Teste pessoal).

Arquivo e versão registrada: `supabase/migrations/20261005173107_private_projects_01_schema_rls.sql`.
Somente a migração 1 foi aplicada; este trabalho não implementa as telas, capas em Storage ou captura por projeto das etapas seguintes.

## Mudanças

- Cliente opcional; empresa, chave da capa e arquivamento opcionais.
- Status válidos: pendente, em_andamento e concluido; padrão pendente.
- Conversão transacional de pausado para pendente sem recriar IDs, auditada pelo mesmo trigger das mudanças futuras.
- A constraint antiga precisa ser removida antes do UPDATE porque não permite pendente. A nova constraint é criada e validada na mesma transação. Nome e datas mantêm suas constraints originais.
- Histórico append-only para clientes: leitura apenas pelo dono do projeto, escrita somente pelo trigger interno. Inclui os timestamps anterior/novo de arquivamento para distinguir esse tipo de alteração.
- As quatro políticas antigas de projetos foram removidas e substituídas por CRUD do criador ativo, sem exceção administrativa ou de gestor.
- Helpers de projeto ignoram membros, departamento e visibilidade ampla. As tabelas/colunas legadas são preservadas.
- O criador segue imutável, pelo WITH CHECK e pelo trigger existente.
- checar_acesso_apontamento mantém os demais ramos da versão 20261005131030. Só o trecho de projeto foi alterado: FOUND para existência, cliente opcional e lookup somente no INSERT ou na mudança do projeto.
- Gestor pode aprovar o apontamento do funcionário sem SELECT no projeto; o acesso aos apontamentos e clientes mantém as regras de revisão existentes.
- Também corrigidos confirm_daily_activity, create_manual_activity, create_gap_activity e confirm_activity_suggestion.
- vw_horas_por_projeto mantém security_invoker e usa LEFT JOIN no cliente, sem expor projetos alheios.
- Índices compostos solicitados e índice de consulta do histórico.

## Validação executada

Antes da mudança, o teste novo falhou com a criação de projeto sem opcionais por usuário comum, como esperado.

Depois da mudança:

- Sete arquivos SQL *_rollback.sql passaram num PostgreSQL 17.5 isolado via PGlite 0.3.14, reconstruindo o schema pelas migrações do checkout. O bootstrap isolado fornece o schema Auth mínimo dos testes.
- A fixture de projeto legado pausado preservou o ID e gerou exatamente um evento pausado -> pendente com ator nulo na execução de migração sem sessão.
- Os mesmos sete arquivos passaram no banco remoto Supabase após a aplicação, com BEGIN/ROLLBACK; nenhum dado de teste foi mantido.
- npm test: 88 testes passaram.
- git diff --check: sem erros de whitespace.
- Consulta pós-aplicação confirmou quatro políticas exclusivas do criador, campos, constraints, índices, RLS do histórico e zero projetos pausados.

O teste novo cobre: criação comum sem opcionais, status, auditoria, alteração de arquivamento, nome/datas inválidos, titular forjado/transferido, delete próprio, clientless insert, inferência de cliente, RPCs manual/lacuna/diária/legada, reenvio sem duplicação, view, associação de membro/visibilidade sem acesso, outro empregado, gestor/admin sem metadados, aprovação pelo gestor, auditoria não forjável e conta inativa.

As fixtures antigas foram atualizadas com nome de usuário, pois o cadastro vigente não aceita perfil sem nome/email. Os testes de acesso/revisão foram ajustados para projetos do criador e para os padrões de cadastro já existentes; não foram removidas as verificações de integridade, revisão e isolamento.

## Limitações e avisos existentes

Docker Desktop não estava executando e não havia psql disponível. Não foi usado o ambiente Docker/Supabase CLI local; a execução isolada e a execução remota com rollback cobrem o SQL.

Não foi feita validação de telas ou builds de site/extensão: não houve alteração de UI nesta migração.

O advisor de segurança apresentou os mesmos avisos antes e depois, sem avisos novos desta migração:

- RPCs SECURITY DEFINER existentes executáveis por authenticated. São os caminhos atuais com validação de sessão/titular; este trabalho preserva esse contrato. [Referência do aviso](https://supabase.com/docs/guides/database/database-linter?lint=0029_authenticated_security_definer_function_executable).
- Proteção contra senhas vazadas já desabilitada no Auth, sem alteração nesta tarefa. [Orientação do Supabase](https://supabase.com/docs/guides/auth/password-security#password-strength-and-leaked-password-protection).

## Reexecutar os testes

Num banco local/de teste com todas as migrações aplicadas e psql disponível:

```powershell
psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" -v ON_ERROR_STOP=1 -f supabase/tests/private_projects_rollback.sql
```

Executar também os outros seis arquivos *_rollback.sql. Eles são testes SQL com DO/RAISE e rollback, não testes pgTAP.

Não reaplicar esta migração no banco remoto: a versão 20261005173107 já está registrada. Não executar reset ou push indiscriminado no banco remoto; há migrações históricas com versões locais/remotas diferentes, anteriores a esta tarefa.

