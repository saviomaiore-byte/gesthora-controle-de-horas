begin;

-- A tabela private.activity_bucket_sync_context estava sem RLS habilitado.
-- Confirmado antes de aplicar: nenhum GRANT direto para anon/authenticated/public
-- nesta tabela; o único acesso existente é através de funções SECURITY DEFINER
-- internas (can_sync_project_bucket, reconcile_activity_segments,
-- reconcile_activity_segments_for, is_device_bucket_sync), que continuam
-- funcionando normalmente pois rodam com os privilégios do dono da função.
-- Nenhuma política é necessária porque não há papel de cliente a autorizar.
ALTER TABLE "private"."activity_bucket_sync_context" ENABLE ROW LEVEL SECURITY;

commit;
