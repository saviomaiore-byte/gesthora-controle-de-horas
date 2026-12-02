-- Root cause (confirmed with live data from profile 098a94c9-3eba-4767-a958-556a82291869,
-- 2026-10-23, after the trigger fix in 20261023170500_fix_bucket_sync_unique_violation.sql
-- was already live): that fix made sincroniza_destino_bucket_apontamento() always
-- reclassify the SEGMENTS behind a bucket before touching the bucket row, which
-- correctly stopped the bucket's own projeto/cliente/empresa from drifting away from
-- its linked apontamento. But when the new destination already matched another bucket
-- of the same day/context (unique_violation), the trigger only released the conflicting
-- bucket (apontamento_id/registered_at = null) -- it left the apontamento that triggered
-- the edit still pointing at that now-ownerless bucket via capture_bucket_id. That
-- apontamento no longer has any function: its hours are already guaranteed by the
-- segments just reclassified, which the next reconciliation folds into the
-- already-existing destination bucket/apontamento. But reconcile_activity_segments_for()
-- only iterates over buckets, never over apontamentos with a dangling capture_bucket_id,
-- so that leftover apontamento stayed forever -- rendering as a duplicate activity in the
-- review UI, and (once its capture_bucket_id pointed at a bucket with apontamento_id
-- distinct from it) tripping "duplicate key value violates unique constraint
-- apontamentos_capture_bucket_id_key" the next time anything tried to link a NEW
-- apontamento to that same bucket.
--
-- This exact pattern was found live in 2 contexts that day (site:app.exemplo.com.br,
-- app:taskmgr.exe) plus 15 further contexts carrying the equivalent "zero-hour ghost
-- apontamento" left by the trigger version before that (which never reclassified
-- segments on the happy path at all) -- all repaired with one-off data fixes applied
-- directly in production on 2026-10-23, in the same session that produced this migration.
--
-- Fix: on unique_violation, also delete the apontamento that triggered the edit (new.id),
-- instead of leaving it pointed at the now-ownerless bucket.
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

 -- A fonte de verdade da reconciliação são os segmentos, não o bucket (que é
 -- recalculado do zero a cada reconcile_activity_segments_for). Reclassificar
 -- só o bucket deixava a mudança "temporária": a próxima reconciliação
 -- completa recalculava o bucket a partir dos segmentos originais (projeto
 -- antigo) e desfazia -- ou pior, recriava -- a reclassificação manual,
 -- causando duplicidade quando o destino antigo já tinha sido usado em
 -- outro apontamento. Reclassifica sempre os segmentos primeiro, não só
 -- quando há conflito de chave única no bucket.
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
  -- Já existe outro bucket do mesmo dia/contexto com esse destino exato. Os
  -- segmentos já foram reclassificados acima e serão absorvidos por ele na
  -- próxima reconciliação. Este bucket perdeu função: libera-o. E o próprio
  -- apontamento que disparou esta edição também perdeu função -- suas horas já
  -- estão garantidas pelos segmentos reclassificados -- então é removido em vez
  -- de ficar pendurado com capture_bucket_id apontando para um bucket sem dono
  -- (a "referência quebrada" que causava duplicatas visíveis na revisão).
  update public.project_activity_buckets set apontamento_id=null,registered_at=null,updated_at=now()
   where id=new.capture_bucket_id and profile_id=new.profile_id;
  delete from public.apontamentos where id=new.id;
 end;
 return new;
end $function$;
