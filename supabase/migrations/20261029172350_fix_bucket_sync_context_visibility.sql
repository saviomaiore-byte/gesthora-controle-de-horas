-- A confirmacao V2 insere activity_bucket_sync_context e em seguida atualiza
-- apontamentos aprovados na mesma chamada. STABLE usa o snapshot inicial da
-- consulta e nao enxerga esse contexto; VOLATILE le o estado atualizado.
-- O predicado de autorizacao da funcao permanece igual.
alter function private.can_sync_project_bucket(uuid, uuid) volatile;
