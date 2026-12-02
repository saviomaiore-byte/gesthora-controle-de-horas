-- Root cause (confirmed live, profile 098a94c9-3eba-4767-a958-556a82291869, 2026-10-23):
-- devolver_registro_para_revisao() raised "Fonte de captura deste registro não foi
-- encontrada entre os segmentos do dia" whenever no segment matched the bucket's current
-- destination -- including the common case of a "ghost" bucket (accounted_seconds=0,
-- horas_gastas=0) left over from an earlier reclassification cycle, which never had any
-- real segment behind it to begin with. The UI shows the same trash icon for these
-- ghosts as for real duplicates, so clicking it to delete a visible zero-hour duplicate
-- surfaced this generic error instead of actually removing anything -- "Tudo que está
-- duplicado está dando isso".
--
-- Fix: when no segment matches AND the apontamento has zero hours (nothing real to send
-- back to the review queue), treat it as a plain removal instead of raising -- release
-- the bucket and delete the apontamento, same as the normal path does after moving
-- segments. Only raise when horas_gastas<>0, since that combination (real hours, no
-- matching segment) is a genuine data inconsistency worth surfacing.
create or replace function private.devolver_registro_para_revisao(p_apontamento_id uuid)
 returns void
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
 uid uuid:=auth.uid(); e public.apontamentos; b public.project_activity_buckets; n integer;
begin
 if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
 select * into e from public.apontamentos where id=p_apontamento_id and profile_id=uid for update;
 if not found then raise exception 'Registro inexistente ou sem acesso'; end if;
 if e.capture_bucket_id is null then
  raise exception 'Este registro não veio da captura automática'; end if;
 if e.timer_session_id is not null then
  raise exception 'Registro de cronômetro não volta para a fila de revisão'; end if;
 select * into b from public.project_activity_buckets
  where id=e.capture_bucket_id and profile_id=uid and apontamento_id=e.id for update;
 if not found then raise exception 'Fonte de captura do registro não encontrada'; end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text||'/'||b.device_id::text,1));
 if exists(select 1 from public.activity_daily where apontamento_id=e.id) then
  raise exception 'Este registro também está ligado à coleta antiga do dia; exclua por lá'; end if;

 -- Solta os segmentos de volta pra pendente, seja o destino atual vindo de
 -- uma classificação feita NA revisão (review_projeto_id/cliente/empresa) ou
 -- do escopo de projeto do próprio agente (projeto_id direto, sem passar pela
 -- revisão) -- "devolver" desfaz os dois casos igual, não só o primeiro.
 -- scope_session_id amarra o segmento à sessão de escopo do agente (FK composta
 -- exige projeto_id preenchido enquanto ela existir); solta junto, senão a
 -- liberação de projeto_id viola activity_capture_segments_check3.
 update public.activity_capture_segments s set
  projeto_id=null,scope_session_id=null,
  review_projeto_id=null,review_cliente_id=null,review_empresa_id=null,review_title=null
 where s.profile_id=uid and s.device_id=b.device_id and s.context_key=b.context_key
  and coalesce(s.review_projeto_id,s.projeto_id) is not distinct from b.projeto_id
  and s.review_cliente_id is not distinct from b.review_cliente_id
  and s.review_empresa_id is not distinct from b.review_empresa_id
  and s.raw_interval && tstzrange(b.day::timestamp at time zone 'America/Sao_Paulo',
    (b.day+1)::timestamp at time zone 'America/Sao_Paulo','[)');
 get diagnostics n=row_count;
 if n=0 and e.horas_gastas<>0 then
  -- Tem horas reais registradas mas nenhum segmento correspondente: a fonte de
  -- captura deste registro genuinamente não existe mais (inconsistência de
  -- dados, não o caso comum).
  raise exception 'Fonte de captura deste registro não foi encontrada entre os segmentos do dia';
 end if;
 -- n=0 com horas_gastas=0 é uma sobra "fantasma" sem nenhum segmento por trás
 -- (resíduo de uma reclassificação anterior) -- não há nada pra devolver pra
 -- revisão; só libera o bucket e remove o apontamento, como uma exclusão.

 update public.project_activity_buckets
  set apontamento_id=null,registered_at=null,updated_at=now() where id=b.id;
 delete from public.apontamentos where id=e.id and profile_id=uid;

 perform private.reconcile_activity_segments_for(uid,b.device_id,array[b.day]);
end $function$;
