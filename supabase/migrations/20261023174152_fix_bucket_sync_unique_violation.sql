-- Root cause (confirmed with live data from profile 098a94c9-3eba-4767-a958-556a82291869,
-- 2026-10-23): sincroniza_destino_bucket_apontamento() keeps a project_activity_buckets
-- row's destination (projeto_id/review_cliente_id/review_empresa_id) in sync whenever
-- someone edits the linked apontamento's destino directly. When the new destination
-- already matched another bucket of the same day/context (same unique key), the UPDATE
-- raised unique_violation, and the trigger silently swallowed it with a comment claiming
-- "the next reconciliation resolves it when that other bucket is processed."
--
-- That claim was false: the next reconcile_activity_segments_for() run found this bucket
-- still carrying its OLD projeto_id, while its linked apontamento now carried the NEW
-- one (changed by the very UPDATE that just fired this trigger) -- a direct mismatch. The
-- function's own bucket-identity check ("Identidade do apontamento diverge do bucket")
-- then aborted the ENTIRE day's reconciliation, not just the reclassified bucket. That
-- blocked every "Registrar o tempo" and "Devolver para revisão" action for the rest of
-- the day, and left two live apontamentos (old bucket + conflicting bucket) pointing at
-- the same real activity, which is what rendered as a visible duplicate in the UI.
--
-- Fix: reclassify the SEGMENTS behind a bucket to the apontamento's new destination
-- on EVERY edit, not only when the bucket update hits unique_violation. The bucket
-- itself is a cache recomputed from scratch on every reconcile_activity_segments_for
-- run; updating only the bucket (even successfully, with no conflict) left the
-- change "temporary" -- the next full-day reconciliation recalculated the bucket
-- from the original segments (old projeto) and silently reverted, or worse,
-- recreated, the manual reclassification, producing a duplicate once the old
-- destination had already been used by another apontamento. This incomplete
-- version of the fix (segments reclassified only inside the unique_violation
-- branch) was applied directly to production ahead of this migration to stop
-- active data corruption, then superseded hours later the same day by always
-- reclassifying segments first, before the committed version below. When the
-- bucket update still hits unique_violation (destination already matches another
-- bucket of the same day/context), the conflicting bucket is released
-- (apontamento_id/registered_at = null) so the next reconciliation folds that time
-- into the already-existing destination bucket instead of recreating a bucket
-- whose projeto_id no longer matches its apontamento.
create or replace function private.sincroniza_destino_bucket_apontamento()
 returns trigger
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare stale public.project_activity_buckets;
begin
 if new.capture_bucket_id is null then return new; end if;
 if new.projeto_id is not distinct from old.projeto_id
   and new.cliente_id is not distinct from old.cliente_id
   and new.empresa_id is not distinct from old.empresa_id then
  return new;
 end if;
 select * into stale from public.project_activity_buckets where id=new.capture_bucket_id and profile_id=new.profile_id;
 if not found then return new; end if;

 update public.activity_capture_segments s set
  review_projeto_id=new.projeto_id, review_cliente_id=new.cliente_id, review_empresa_id=new.empresa_id
 where s.profile_id=new.profile_id and s.device_id=stale.device_id and s.context_key=stale.context_key
  and s.projeto_id is not distinct from stale.projeto_id
  and s.review_projeto_id is not distinct from stale.projeto_id
  and s.review_cliente_id is not distinct from stale.review_cliente_id
  and s.review_empresa_id is not distinct from stale.review_empresa_id
  and s.raw_interval && tstzrange(stale.day::timestamp at time zone 'America/Sao_Paulo',
    (stale.day+1)::timestamp at time zone 'America/Sao_Paulo','[)');

 begin
  update public.project_activity_buckets set
   projeto_id=new.projeto_id,review_cliente_id=new.cliente_id,review_empresa_id=new.empresa_id,
   updated_at=now()
  where id=new.capture_bucket_id and profile_id=new.profile_id;
 exception when unique_violation then
  update public.project_activity_buckets set apontamento_id=null,registered_at=null,updated_at=now()
   where id=new.capture_bucket_id and profile_id=new.profile_id;
 end;
 return new;
end $function$;
