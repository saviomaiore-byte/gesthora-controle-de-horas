# Banco local

Pré-requisitos: Docker Desktop em execução e Supabase CLI disponível.

Na raiz do projeto:

```powershell
npx supabase start
npx supabase db reset
```

O reset aplica, em ordem, todas as migrações de `supabase/migrations`. Os arquivos em `supabase/tests` devem ser executados por um cliente PostgreSQL conectado ao banco local na porta 54322. Eles usam `begin/rollback` e não preservam os dados criados.

Alterações de schema devem sempre entrar como uma nova migração antes de serem aplicadas no projeto remoto.
