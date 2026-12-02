# Projetos privados — migração 2/4: capas

Aplicada em 2026-10-05 no projeto Supabase `SEU-PROJETO`.
Versão registrada: `20261005180422_private_projects_02_covers.sql`.
Depende de `20261005173107_private_projects_01_schema_rls.sql`.

## Contrato de armazenamento

- Bucket `project-covers`, **privado** (`public = false`).
- Limite de arquivo: 5 MiB, `5242880` bytes (5 MB no produto).
- MIME permitido: `image/jpeg`, `image/png`, `image/webp`. SVG excluído.
- Caminho exato: `{user_id}/{project_id}/{arquivo}`, sem subpastas adicionais.
- SELECT, INSERT, UPDATE e DELETE exigem o prefixo do usuário autenticado e
  um projeto criado por ele. A consulta ao projeto herda a RLS da migração 1,
  incluindo a exigência de conta ativa. Sem exceção para gestores/admins.
- UPDATE usa USING e WITH CHECK; não permite mover a capa para projeto alheio.
- Não foram alteradas políticas de outros buckets, nem adicionadas chaves/API
  privilegiadas ao frontend ou ao agente.
- `projeto_cover_key_valida` impede URLs e chaves de outro usuário/projeto em
  `projetos.cover_key`. NULL continua permitido. Não exige existência prévia do
  objeto; cabe ao fluxo de upload salvar a chave depois do envio bem-sucedido.

## Integração no frontend (etapa de implementação da tela)

Usar o cliente Supabase autenticado existente, com a chave pública e a sessão
do próprio usuário. Nunca usar `service_role` ou `sb_secret_*` no cliente/agente.

1. Validar MIME/tamanho na interface; a API Storage também aplica as restrições
   configuradas no bucket. Enviar por `.storage.from('project-covers').upload()`
   com um nome de arquivo novo, por exemplo `{userId}/{projectId}/{uuid}.webp`.
2. Depois do upload, atualizar apenas a chave em `projetos.cover_key`.
3. Para exibir, chamar `.storage.from('project-covers').createSignedUrl(coverKey, 300)`.
   Manter a URL apenas em memória; renovar perto da expiração. Não gravá-la no
   banco, logs, localStorage ou dados distribuídos do agente.
4. Na substituição, manter o arquivo anterior até confirmar o novo upload e a
   atualização do projeto; depois remover o antigo pela API Storage. Na remoção,
   usar a API Storage e limpar a chave. Não excluir metadados por SQL em produção.

Uma URL assinada concede acesso temporário a quem a possuir, mesmo sem sessão.
O teste anônimo cobre leitura direta sem assinatura. A duração de 300 segundos
é o contrato para a futura interface; esta migração não introduz frontend nem
um endpoint de assinatura que limite todos os pedidos possíveis a esse prazo.

## Verificação executada

- Antes da migração, o teste novo falhou por ausência do bucket (RED confirmado).
- Todos os **8 scripts SQL rollback** passaram em PostgreSQL 17.5/PGlite isolado.
- `project_covers_rollback.sql` passou também no Supabase remoto, com rollback.
- **88 testes do aplicativo passaram**.
- Configuração do bucket, quatro policies e constraint conferidas no remoto.
- Auditor de segurança: nenhum alerta novo. Permanecem os avisos anteriores de
  10 RPCs SECURITY DEFINER acessíveis a authenticated e proteção de senhas
  vazadas desativada, já registrados na migração 1.

O teste cobre criação/leitura/substituição/upsert/exclusão de metadados pelo
criador; rejeição de prefixo alheio, projeto alheio, IDs malformados, subpastas,
movimentação para projeto alheio, URLs no cover_key e chave alheia; leitura e
escrita anônimas; conta inativa. Todos os usuários e objetos de teste são
temporários e revertidos.

O Storage remoto utiliza índices por versão e índices parciais para objetos
atuais. O laboratório e o teste de upsert foram ajustados para refletir esses
índices após a primeira execução remota detectar a diferença do ambiente.

**Limites da verificação:** os testes SQL exercitam a autorização de metadados,
não enviam bytes para o serviço Storage nem geram URLs reais. A restrição de
tamanho/MIME foi conferida na configuração. Upload/download e expiração real
pela API ainda precisam de um teste com usuários autenticados na integração da
tela. Docker local estava indisponível; o laboratório usa PGlite 0.3.14 com
PostgreSQL 17, sem adicionar dependências ao projeto.

Para testar DELETE no script de rollback, `storage.allow_delete_query` é
habilitado apenas na transação de fixtures. Isso não deve ser usado no produto.

## Referências

- [Buckets privados e modelos de acesso](https://supabase.com/docs/guides/storage/buckets/fundamentals)
- [Limites de arquivo](https://supabase.com/docs/guides/storage/uploads/file-limits)
- [Downloads e URLs assinadas](https://supabase.com/docs/guides/storage/serving/downloads)

Não reaplicar esta migração manualmente no banco remoto: já consta no histórico.
As migrações 3 e 4 não estão incluídas nesta entrega.
