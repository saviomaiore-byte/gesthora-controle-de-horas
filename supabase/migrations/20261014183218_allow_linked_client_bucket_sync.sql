-- Some approved bucket entries predate the current project/client shape and
-- use a client linked through projeto_clientes while projetos.cliente_id is
-- NULL. Device reconciliation must retain those entries without weakening the
-- transaction-scoped device/bucket capability or allowing unrelated clients.
create or replace function private.is_device_bucket_sync(p_new jsonb,p_old jsonb)
returns boolean language sql stable security definer set search_path='' as $function$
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
 and (p_old is null or (p_new-array['horas_gastas','descricao','updated_at'])=(p_old-array['horas_gastas','descricao','updated_at'])))
$function$;
revoke all on function private.is_device_bucket_sync(jsonb,jsonb) from public,anon;
-- Chamada de dentro de checar_empresa_apontamento, que roda como invoker
-- (authenticated) — sem o grant de volta aqui, nenhuma atualização de
-- apontamento com empresa_id passa pela trigger, mesmo sendo security
-- definer (security definer só muda com que privilégio o corpo roda,
-- não se o chamador pode invocar a função).
grant execute on function private.is_device_bucket_sync(jsonb,jsonb) to authenticated;
