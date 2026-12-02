-- Root cause (confirmed live, profile 098a94c9-3eba-4767-a958-556a82291869, 2026-10-23):
-- sincroniza_destino_bucket_apontamento() matched "segments currently classified as this
-- bucket's destination" with `s.review_projeto_id IS NOT DISTINCT FROM stale.projeto_id`.
-- That only matches segments that ALREADY carry an explicit review_projeto_id override
-- equal to the bucket's projeto_id. It never matches the most common case: a segment
-- still on its ORIGINAL classification (review_projeto_id is null, projeto_id is the
-- bucket's projeto_id) -- exactly what every segment looks like the first time someone
-- reclassifies a freshly auto-scoped activity to a different project.
--
-- Effect: reclassifying such an apontamento (e.g. time wrongly auto-scoped to the wrong
-- project while it was left active) ran the trigger, found 0 matching segments, so the
-- UPDATE reclassified nothing. When the new destination also collided with an existing
-- bucket (unique_violation), the old bucket was released and the triggering apontamento
-- deleted anyway -- but since the segments were never actually reclassified, that time
-- was NOT carried over to the new destination. The next reconciliation recomputed the
-- bucket from the still-unchanged segments and recreated an apontamento under the OLD
-- (wrong) project, which looked to the user like the edit "duplicated" instead of fixing
-- the classification.
--
-- Fix: match a segment's effective destination the same way
-- reconcile_activity_segments_for groups buckets, with coalesce(review_projeto_id,projeto_id)
-- instead of comparing review_projeto_id alone.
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

 -- O destino "efetivo" de um segmento é coalesce(review_projeto_id,projeto_id) --
 -- o mesmo cálculo que reconcile_activity_segments_for usa pra agrupar em
 -- buckets. Comparar s.review_projeto_id direto com stale.projeto_id (como a
 -- versão anterior fazia) não batia nos segmentos que ainda estavam na
 -- classificação original (review_projeto_id null), que é o caso mais comum:
 -- a primeira vez que alguém reclassifica uma atividade recém-capturada. Esses
 -- segmentos nunca eram reclassificados, a hora não ia pra lugar nenhum, e o
 -- apontamento antigo era removido no conflito sem que o tempo reaparecesse.
 update public.activity_capture_segments s set
  review_projeto_id=new.projeto_id, review_cliente_id=new.cliente_id, review_empresa_id=new.empresa_id
 where s.profile_id=new.profile_id and s.device_id=stale.device_id and s.context_key=stale.context_key
  and coalesce(s.review_projeto_id,s.projeto_id) is not distinct from stale.projeto_id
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
  delete from public.apontamentos where id=new.id;
 end;
 return new;
end $function$;
