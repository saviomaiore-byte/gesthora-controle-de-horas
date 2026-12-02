-- Produto (decisão do usuário, 2026-10-23): "devolver para revisão" (ícone de
-- lixeira em Registros) só sabia desfazer uma classificação feita NA fila de
-- revisão (review_projeto_id/cliente/empresa). Quando o tempo foi atribuído
-- DIRETO pelo agente -- porque um projeto estava selecionado como "ativo" no
-- computador no momento da captura, sem nunca passar pela fila -- a RPC
-- recusava com "Este tempo é atribuído ao projeto pelo próprio agente, não
-- pela fila de revisão; mude o escopo do projeto ou use a pausa do agente". A
-- UI mostra o mesmo ícone de lixeira nos dois casos (voltaParaRevisao em
-- RecordsContent.tsx só olha capture_bucket_id/timer_session_id, não distingue
-- escopo direto de classificação via revisão), então a recusa parecia um bug.
--
-- Decisão: a lixeira passa a devolver os dois casos igual, soltando também o
-- projeto_id direto do segmento (não só os overrides de revisão), convertendo
-- de volta pra tempo pendente de classificação.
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
 update public.activity_capture_segments s set
  projeto_id=null,review_projeto_id=null,review_cliente_id=null,review_empresa_id=null,review_title=null
 where s.profile_id=uid and s.device_id=b.device_id and s.context_key=b.context_key
  and coalesce(s.review_projeto_id,s.projeto_id) is not distinct from b.projeto_id
  and s.review_cliente_id is not distinct from b.review_cliente_id
  and s.review_empresa_id is not distinct from b.review_empresa_id
  and s.raw_interval && tstzrange(b.day::timestamp at time zone 'America/Sao_Paulo',
    (b.day+1)::timestamp at time zone 'America/Sao_Paulo','[)');
 get diagnostics n=row_count;
 if n=0 then
  raise exception 'Fonte de captura deste registro não foi encontrada entre os segmentos do dia';
 end if;

 update public.project_activity_buckets
  set apontamento_id=null,registered_at=null,updated_at=now() where id=b.id;
 delete from public.apontamentos where id=e.id and profile_id=uid;

 perform private.reconcile_activity_segments_for(uid,b.device_id,array[b.day]);
end $function$;
