-- private.is_device_bucket_sync ficou sem execute para authenticated (um
-- drop/create posterior não reconcedeu). Como checar_acesso_apontamento a
-- chama logo no início, QUALQUER insert/update de apontamento feito pelo
-- site falhava com "permission denied for function is_device_bucket_sync".
-- A função é só um predicado de capacidade preso a txid_current(), como
-- can_write_record e can_sync_project_bucket, que já têm o mesmo grant.
grant execute on function private.is_device_bucket_sync(jsonb, jsonb) to authenticated;
