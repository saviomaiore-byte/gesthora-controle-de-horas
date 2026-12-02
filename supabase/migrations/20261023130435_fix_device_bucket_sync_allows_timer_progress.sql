-- Root cause (confirmed with live data from profile 098a94c9-3eba-4767-a958-556a82291869,
-- bucket a5a043c7-bb7d-4e99-9187-e8e59f8acfee / apontamento 31ebd718-d104-4083-acb1-81ea9e2fae14,
-- 2026-10-23): reconcile_activity_segments_for() legitimately UPDATEs hora_inicio/hora_fim
-- on an existing apontamento every sync cycle, as the project timer keeps advancing.
-- The checar_acesso_apontamento trigger bypass is_device_bucket_sync() excluded only
-- {horas_gastas, descricao, updated_at} from the before/after comparison -- it never
-- excluded hora_inicio/hora_fim, which this exact sync path also changes. So the very
-- first UPDATE after the initial INSERT always failed the comparison, is_device_bucket_sync
-- returned false, auth.uid() is null (device credential path has no user JWT), and the
-- trigger raised 'Usuário sem acesso ativo'. Because this exception aborts the whole
-- ingest_device_activity_segments_v2 transaction, every segment in that sync batch was
-- rolled back -- not just the one bucket with an active timer -- so the agent silently
-- stopped persisting ANY data (both project and non-project buckets) for over an hour
-- after the first successful cycle with an active project session.
--
-- Fix: add hora_inicio and hora_fim to both exclusion lists (project-linked and
-- client/company-linked bucket branches), matching the fields reconcile_activity_segments_for
-- actually writes on each sync. Applied directly to production on 2026-10-23 to stop
-- active data loss; this migration documents that change in the repo.
create or replace function private.is_device_bucket_sync(p_new jsonb, p_old jsonb)
 returns boolean
 language sql
 stable security definer
 set search_path to ''
as $function$ select (
 select exists(select 1 from private.device_capture_write_context d
 join private.activity_bucket_sync_context c on c.transaction_id=d.transaction_id and c.profile_id=d.profile_id
 join public.project_activity_buckets b on b.id=c.bucket_id and b.profile_id=d.profile_id and b.device_id=d.device_id
 join public.projetos p on p.id=b.projeto_id and p.created_by=d.profile_id
 where d.transaction_id=txid_current() and c.apontamento_id=(p_new->>'id')::uuid and b.apontamento_id=c.apontamento_id
 and (p_new->>'profile_id')::uuid=d.profile_id and (p_new->>'capture_bucket_id')::uuid=b.id
 and (p_new->>'projeto_id')::uuid=b.projeto_id and (p_new->>'data')::date=b.day
 and p_new->>'descricao'=b.review_label and abs((p_new->>'horas_gastas')::numeric-b.accounted_seconds/3600)<0.00000001
 and p_new->>'modo'='manual' and p_new->>'status'='finalizado' and p_new->>'approval_status'='aprovado'
 and ((p_new->>'cliente_id')::uuid is not distinct from p.cliente_id
   or ((p_new->>'cliente_id')::uuid is not null and exists(
     select 1 from public.projeto_clientes pc where pc.projeto_id=p.id and pc.cliente_id=(p_new->>'cliente_id')::uuid)))
 and (p_old is null or (p_new-array['horas_gastas','descricao','updated_at','hora_inicio','hora_fim'])=(p_old-array['horas_gastas','descricao','updated_at','hora_inicio','hora_fim'])))
) or
 exists(select 1 from private.device_capture_write_context d
 join private.activity_bucket_sync_context c on c.transaction_id=d.transaction_id and c.profile_id=d.profile_id
 join public.project_activity_buckets b on b.id=c.bucket_id and b.profile_id=d.profile_id and b.device_id=d.device_id
 where d.transaction_id=txid_current() and c.apontamento_id=(p_new->>'id')::uuid and b.apontamento_id=c.apontamento_id
 and (p_new->>'profile_id')::uuid=d.profile_id and (p_new->>'capture_bucket_id')::uuid=b.id
 and b.projeto_id is null and (b.review_cliente_id is not null or b.review_empresa_id is not null)
 and (p_new->>'projeto_id') is null and (p_new->>'data')::date=b.day
 and p_new->>'descricao'=b.review_label and abs((p_new->>'horas_gastas')::numeric-b.accounted_seconds/3600)<0.00000001
 and p_new->>'modo'='manual' and p_new->>'status'='finalizado' and p_new->>'approval_status'='aprovado'
 and (p_new->>'cliente_id')::uuid is not distinct from b.review_cliente_id
 and (p_new->>'empresa_id')::uuid is not distinct from b.review_empresa_id
 and (p_old is null or (p_new-array['horas_gastas','descricao','updated_at','hora_inicio','hora_fim'])=(p_old-array['horas_gastas','descricao','updated_at','hora_inicio','hora_fim'])))$function$;
