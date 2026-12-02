# Projetos privados — etapa 3/4: captura sem contagem dupla

Aplicada no Supabase `SEU-PROJETO`, em 2026-10-05:

- `20261005185152_private_projects_03_segments.sql`
- `20261005185541_private_projects_03_segment_indexes.sql` (complemento aditivo de índices após auditoria).

Não reaplicar: ambas constam no histórico remoto. O complemento preserva o
conteúdo da primeira migração já aplicada. Nenhuma interface/agente foi
convertido para V2 nesta etapa; essa integração pertence à etapa 4.

## Estruturas e invariantes

`activity_daily` continua com sua chave e significado originais. A V2 usa:

- `activity_capture_segments`: PK `(profile_id,device_id,segment_id)`, com UUID
  persistido pelo coletor, sem relação com posição/ordem do lote. Guarda início,
  fim, segundos e intervalos ativos **brutos**, além dos intervalos e segundos
  **contabilizados**. Contexto, projeto e sessão de escopo pertencem à evidência.
- `project_activity_buckets`: chave única com NULLS NOT DISTINCT por
  `(profile_id,device_id,day,projeto_id,context_key)`. Segundos efetivos e ligação
  única ao apontamento oficial. Fora de projeto continua sendo evidência/bucket,
  sem criação automática de apontamento oficial.
- `activity_segment_sync_state`: última versão aceita por pessoa/dispositivo.
- `project_capture_scope_sessions`: registro de UUID de escopo vinculado a uma
  conta, dispositivo e projeto. Primeira/última evidência observada; não é ainda
  o controle de entrada/saída da página. A etapa 4 acrescenta esse ciclo de vida.
- `private.activity_bucket_sync_context`: autorização interna e transitória por
  transação, dono, bucket e apontamento. Sem acesso de escrita pelo cliente.

As quatro tabelas públicas novas têm RLS de leitura apenas pelo titular ativo;
o cliente não pode inserir/alterar/excluir evidência ou buckets diretamente.
O executor interno valida tudo; a RPC pública é SECURITY INVOKER e não admite
anon. Nenhuma chave privilegiada foi introduzida no frontend/agente.

## Contrato da RPC

`public.ingest_activity_segments_v2(p_device uuid,p_captured_at timestamptz,p_segments jsonb)`
retorna JSON com `accepted`, `segments_received`, `last_accepted_sync` e
`accounted_seconds` (total V2 do dispositivo, incluindo buckets fora de projeto).

Cada elemento aceita:

```json
{
  "segment_id": "UUID criado uma vez e persistido no coletor",
  "start_at": "timestamp ISO com fuso",
  "end_at": "timestamp ISO com fuso",
  "active_seconds": 60,
  "context_key": "app:editor.exe",
  "context_label": "Editor",
  "project_id": "UUID opcional",
  "scope_session_id": "UUID opcional"
}
```

Quando `active_seconds` é a duração inteira, o intervalo todo é ativo; quando
é zero, não há intervalo ativo. Para atividade parcial, fornecer
`active_intervals: [{start_at,end_at},...]`. A soma exata precisa corresponder aos
segundos declarados, sem sobreposições. Não se presume distribuição uniforme:
isso descontaria inatividade como se fosse trabalho real.

- Intervalos são `[início,fim)`, permitindo troca de projeto no mesmo instante.
- Segmento até 24 horas; intervalo recente, desde o início dos últimos 7 dias
  civis de São Paulo; fim não pode ultrapassar `p_captured_at`.
- Sincronização capturada até uma hora atrás, ou até 5 minutos à frente por
  tolerância de relógio. Para reprocessar o dia, enviar uma versão atual.
- Até 5000 segmentos, 5 MiB de JSON, 100 intervalos por segmento e 10000 no lote.
- Dispositivo deve já estar autorizado em `capture_devices`; permanece o limite
  atual de um computador cadastrado por pessoa. A etapa 4 integra o pareamento.
- UUID, início, contexto, projeto e sessão não podem ser reutilizados para uma
  identidade diferente. Uma revisão mais nova pode corrigir fim/atividade.
- Lotes são incrementais: omitir um segmento não apaga evidência. Correções
  precisam reenviar sua mesma identidade. Ordenar o lote de outra maneira não
  muda sua identidade nem duplica totais.
- Versão anterior é recusada; mesma versão com payload diferente é recusada.
  Reenvio idêntico, inclusive com segmentos reordenados, é aceito.
- Lock por pessoa (compartilhado com V1/cronômetro) e por pessoa/dispositivo;
  validação, gravação, reconciliação, oficiais e watermark na mesma transação.
- Sem sobreposição bruta entre segmentos do mesmo dispositivo; limite combinado
  de 60 segundos ativos por minuto entre todos os contextos/projetos.

## Precedência, histórico e apontamentos

Intervalos de apontamentos `modo='ponto'` em andamento ou finalizados têm
precedência, independentemente do projeto ou aplicativo. O bruto fica intacto;
a V2 contabiliza a diferença entre seus intervalos ativos e a união dos
intervalos manuais. Timers finalizados continuam sendo considerados na captura
recebida depois. Criar/alterar/excluir um intervalo manual reconcilia somente os
dias que intersectam sua janela anterior/nova.

Histórico de status/arquivamento valida a disponibilidade no período capturado,
permitindo evidência anterior à conclusão e rejeitando períodos posteriores.
`project_status_events.event_order` acrescenta ordem monotônica para desempatar
novos eventos com o mesmo timestamp. Antes do rollout foi confirmado que não
havia eventos históricos empatados. Não foram recriados projetos nem IDs.

O oficial é um apontamento existente `manual/finalizado/aprovado`, com
`capture_bucket_id`, seguindo as mesmas validações de cliente opcional e empresa.
Atualizações usam a referência existente; registros cujo valor não mudou são
poupados. Só o escritor com autorização interna pode sincronizar sua duração e
descrição. Não se usa um GUC que o cliente consiga falsificar.

Quando um timer tardio suprime todo o tempo, o oficial calculado mantém seu ID e
fica com zero horas. A constraint de duração continua exigindo tempo positivo
para registros comuns; zero só é permitido com fonte V2 protegida. Essa fonte
não pode ser atribuída pelo cliente. Nem o administrador titular pode reabrir
um oficial calculado e desviar sua duração/projeto/dia/modo; ajustes permitidos
de janela/classificação da regra anterior continuam sem mudar a duração.

V1 e V2 não podem contabilizar o mesmo dia: ingestão V2 recusa dias já confirmados
na V1; ingestão/confirmação diária V1 recusa dias com buckets V2. Dados V1
pendentes são preservados. A etapa 4 deve usar a fonte correta por dia e não
enviar simultaneamente o mesmo dia pelos dois caminhos.

## Verificação e revisão

Antes da aplicação:

- Teste RED confirmou ausência da RPC.
- 10 scripts SQL rollback passaram em PostgreSQL 17.5/PGlite e em PostgreSQL
  17.5 nativo Windows, antes da chegada da migração paralela descrita abaixo.
- Teste principal: Editor 09:00–09:10 fora, 09:10–09:25 A, 09:25–09:40 B =
  **600/900/900 segundos**; reenvio do dia, inclusive reordenado, sem duplicação.
- Troca dentro do minuto, pausa/inatividade da captura, sobreposição, lote
  repetido/antigo, dispositivo/projeto indevido, proteção de aprovados, GUC
  forjado, timer tardio, supressão total/restauração, timer em andamento/finalizado
  e evidência histórica anterior/posterior à conclusão passaram.
- 6000 segmentos históricos: timer novo não reescreve dias não afetados.
- Quatro testes em conexões PostgreSQL simultâneas passaram: replay idêntico;
  lote antigo concorrente; captura + timer (40 s automáticos + 20 s manuais =
  60 s); V1/V2 concorrentes. O segundo escritor foi observado aguardando o lock.
- `npm test`: **91/91**.

Após a aplicação:

- 9 scripts SQL passaram no Supabase com rollback, incluindo regressão de gestor
  aprovando apontamento que referencia projeto privado de funcionário. O teste
  de volume histórico ficou no laboratório para não gerar carga extra remota.
- RPC invoker, RLS nas quatro tabelas, bloqueio de anon e de INSERT direto
  conferidos. Nenhuma fixture ficou nas tabelas V2 ou no contexto interno.
- Nenhum aviso de segurança novo. Permanecem os 10 RPCs antigos SECURITY DEFINER
  autenticados e proteção de senhas vazadas desativada. Referências:
  [RPCs privilegiados](https://supabase.com/docs/guides/database/database-linter?lint=0029_authenticated_security_definer_function_executable),
  [proteção de senhas](https://supabase.com/docs/guides/auth/password-security#password-strength-and-leaked-password-protection).
- A auditoria de desempenho apontou índices nas novas FKs; corrigidos por
  complemento aditivo. Restam seis avisos anteriores de FKs sem índice em outras
  tabelas e índices sem uso registrado, incluindo os recém-criados.
  [FKs](https://supabase.com/docs/guides/database/database-linter?lint=0001_unindexed_foreign_keys),
  [índices sem uso](https://supabase.com/docs/guides/database/database-linter?lint=0005_unused_index).

Revisão independente exigiu três correções, todas reproduzidas em RED e depois
verificadas em GREEN: histórico de projetos concluídos/arquivados; proteção de
identidade mesmo ao tentar reabrir; trabalho limitado aos intervalos afetados.
As asserções de valores foram reforçadas com IS DISTINCT FROM para que uma linha
ausente não passe como se o resultado fosse correto.

### Decisões sobre os limites da revisão

- Concorrência: não ficou apenas na revisão/PGlite; demonstrada com três conexões
  nativas reais. Custo residual: não é um ensaio de carga distribuída em produção.
- Pausa do cronômetro manual: a interface atual não oferece essa ação, e o banco
  remoto não tinha timers `ponto/pausado`. Pausa/inatividade da captura foi testada.
  Se a etapa 4 oferecer pausa manual, deve registrar intervalos fechados de cada
  execução; não basta alternar `status='pausado'` no modelo atual. Custo se essa
  condição for ignorada: horas manuais e automáticas podem ficar inconsistentes.
- Ciclo de vida do escopo: fica na etapa 4; esta etapa registra evidência e vínculo.
  Custo de integração incorreta: registros podem receber o projeto errado.
- Compatibilidade com produção: complementada pelos nove testes remotos reais.
  Custo residual: esses testes não exercitam a futura interface/cliente V2.
- Regras anteriores de classificação/revisão: preservadas para registros comuns;
  registros calculados V2 recebem a proteção adicional de fonte. Custo: a tela
  deve oferecer ações compatíveis com essa restrição, sem prometer reabertura.

## Alteração paralela encontrada na última checagem local

Enquanto esta entrega era validada, apareceu no checkout
`20261005192000_context_classification_01_rules_allocations.sql`, de outro trabalho.
Ela cria uma versão de `confirm_daily_activity` com **seis** parâmetros, incluindo
dois opcionais, mantendo a antiga versão de quatro parâmetros. Isso deixa as
chamadas SQL antigas ambíguas. Na última execução local combinada, 7 dos 11
scripts passaram e quatro falharam:

- `private_projects_rollback.sql`
- `review_rollback.sql`
- `tool_contexts_rollback.sql`
- `context_classification_rollback.sql`

Nos três primeiros, o erro foi `function public.confirm_daily_activity(...) is
not unique`. O teste adicional de classificação falhou com `Lote contém contexto
inválido`; esse cenário pertence à alteração paralela e precisa ser corrigido
junto com ela. O arquivo
paralelo foi preservado e não foi aplicado por esta entrega. Os nove testes no
Supabase aplicado passaram; portanto, não declarar a árvore local combinada
como integralmente verde até resolver essa integração.

Antes de aplicar a migração de classificação, resolver o contrato RPC: substituir
a assinatura antiga mantendo compatibilidade por defaults, ou usar outro nome
para a versão estendida. Conferir dependências, privilégios da nova assinatura,
manter os bloqueios V1/V2 e repetir a suíte completa. Não mascarar o conflito
somente adicionando casts aos testes.

## Reproduzir os testes concorrentes

`supabase/tests/run_activity_segments_concurrency.mjs` inicia banco local limitado
a 127.0.0.1 e o encerra ao terminar. Instalar em uma pasta TEMP separada
`embedded-postgres@17.5.0-beta.15` e `pg@8.16.3`, com versões fixas; passar a pasta
do repositório e a pasta TEMP como os dois argumentos do script. Não adiciona
dependências ao aplicativo. A ferramenta é documentada pelo
[mantenedor](https://github.com/leinelissen/embedded-postgres).

Docker não ficou disponível; o PostgreSQL nativo portátil substituiu essa
dependência. As fixtures e dados do laboratório nunca foram enviados ao remoto.
No remoto, os testes SQL usam BEGIN/ROLLBACK.

## Atualização posterior — classificação aplicada

Em 05/10/2026, a classificação foi corrigida e aplicada como
20261005200327_context_classification_01_rules_allocations.sql.
As quatro falhas de integração descritas acima foram resolvidas: os 12 scripts
SQL locais e os 11 remotos passaram. Detalhes e limites atuais em
CONTEXT_CLASSIFICATION_MIGRATION_01.md. O relato anterior permanece como
histórico da verificação no momento desta entrega.

