-- Produto: "devolver para revisão" (ícone de lixeira em Registros) só sabia
-- desfazer uma classificação feita NA fila de revisão (review_projeto_id/
-- cliente/empresa). Quando o tempo foi atribuído DIRETO pelo agente -- porque
-- um projeto estava selecionado como "ativo" no computador no momento da
-- captura, sem nunca passar pela fila -- a RPC recusava com "Este tempo é
-- atribuído ao projeto pelo próprio agente, não pela fila de revisão; mude o
-- escopo do projeto ou use a pausa do agente". A UI mostra o mesmo ícone de
-- lixeira nos dois casos, então a recusa parecia um bug de "devolver não
-- funciona". Decisão do usuário (2026-10-23): a lixeira deve devolver os dois
-- casos igual, soltando também o projeto_id direto do segmento, não só os
-- overrides de revisão.
--
-- Monta dois cenários no mesmo teste: (A) segmento com projeto_id direto do
-- agente, nunca revisado (registered_at null) -- o caso que antes falhava; e
-- (B) segmento pendente classificado NA revisão (review_projeto_id, registered_at
-- preenchido) -- o caso que já funcionava, garantindo que não regrediu. Tudo
-- dentro de uma transação revertida; não grava nada.
begin;

do $$
declare
  profile uuid; device uuid; proj uuid;
  bucket_a uuid; entry_a uuid; bucket_b uuid; entry_b uuid;
begin
  select profile_id,device_id into profile,device from public.capture_devices limit 1;
  if profile is null then raise exception 'Nenhum capture_device disponível pra testar'; end if;
  select id into proj from public.projetos where created_by=profile and cliente_id is null limit 1;
  if proj is null then raise exception 'Nenhum projeto sem cliente disponível pra testar'; end if;
  perform set_config('request.jwt.claim.sub',profile::text,true);
  perform set_config('request.jwt.claim.role','authenticated',true);

  bucket_a:=gen_random_uuid(); entry_a:=gen_random_uuid();
  bucket_b:=gen_random_uuid(); entry_b:=gen_random_uuid();

  -- (A) Escopo direto do agente: projeto_id preenchido no segmento, nunca
  -- passou pela revisão (bucket.registered_at fica null).
  insert into public.activity_capture_segments(profile_id,device_id,segment_id,raw_start_at,raw_end_at,
    raw_active_seconds,raw_active_intervals,accounted_intervals,accounted_seconds,
    context_key,context_label,projeto_id,evidence_captured_at)
  values(profile,device,gen_random_uuid(),now()-interval '10 minutes',now()-interval '9 minutes',
    60,
    tstzmultirange(tstzrange(now()-interval '10 minutes',now()-interval '9 minutes','[)')),
    tstzmultirange(tstzrange(now()-interval '10 minutes',now()-interval '9 minutes','[)')),60,
    'test:devolver-direto-'||entry_a,'Teste devolver direto',proj,now()-interval '9 minutes');
  insert into private.device_capture_write_context values(txid_current(),profile,device);
  insert into public.project_activity_buckets(id,profile_id,device_id,day,context_key,review_label,
    accounted_seconds,projeto_id,apontamento_id,review_start_at,review_end_at)
  values(bucket_a,profile,device,current_date,'test:devolver-direto-'||entry_a,'Teste devolver direto',60,proj,entry_a,
    now()-interval '10 minutes',now()-interval '9 minutes');
  insert into private.activity_bucket_sync_context(transaction_id,profile_id,bucket_id,apontamento_id)
  values(txid_current(),profile,bucket_a,entry_a);
  insert into public.apontamentos(id,profile_id,projeto_id,data,hora_inicio,hora_fim,descricao,horas_gastas,
    modo,status,approval_status,tipo,capture_bucket_id)
  values(entry_a,profile,proj,current_date,now()-interval '10 minutes',now()-interval '9 minutes','Teste devolver direto',60.0/3600,
    'manual','finalizado','aprovado','projeto',bucket_a);
  delete from private.device_capture_write_context where transaction_id=txid_current();
  delete from private.activity_bucket_sync_context where transaction_id=txid_current();

  perform private.devolver_registro_para_revisao(entry_a);

  if exists(select 1 from apontamentos where id=entry_a) then
    raise exception 'FAIL (A): apontamento deveria ter sido removido';
  end if;
  if exists(
    select 1 from activity_capture_segments
    where context_key='test:devolver-direto-'||entry_a and (projeto_id is not null or review_projeto_id is not null)
  ) then raise exception 'FAIL (A): segmento de escopo direto deveria ter voltado a pendente (projeto_id null)'; end if;

  -- (B) Classificado NA revisão: segmento pendente (projeto_id null) com
  -- review_projeto_id preenchido, bucket já registrado (registered_at não nulo).
  -- Continua funcionando como antes.
  insert into public.activity_capture_segments(profile_id,device_id,segment_id,raw_start_at,raw_end_at,
    raw_active_seconds,raw_active_intervals,accounted_intervals,accounted_seconds,
    context_key,context_label,projeto_id,review_projeto_id,evidence_captured_at)
  values(profile,device,gen_random_uuid(),now()-interval '10 minutes',now()-interval '9 minutes',
    60,
    tstzmultirange(tstzrange(now()-interval '10 minutes',now()-interval '9 minutes','[)')),
    tstzmultirange(tstzrange(now()-interval '10 minutes',now()-interval '9 minutes','[)')),60,
    'test:devolver-revisado-'||entry_b,'Teste devolver revisado',null,proj,now()-interval '9 minutes');
  insert into private.device_capture_write_context values(txid_current(),profile,device);
  insert into public.project_activity_buckets(id,profile_id,device_id,day,context_key,review_label,
    accounted_seconds,projeto_id,apontamento_id,registered_at,review_start_at,review_end_at)
  values(bucket_b,profile,device,current_date,'test:devolver-revisado-'||entry_b,'Teste devolver revisado',60,proj,entry_b,now(),
    now()-interval '10 minutes',now()-interval '9 minutes');
  insert into private.activity_bucket_sync_context(transaction_id,profile_id,bucket_id,apontamento_id)
  values(txid_current(),profile,bucket_b,entry_b);
  insert into public.apontamentos(id,profile_id,projeto_id,data,hora_inicio,hora_fim,descricao,horas_gastas,
    modo,status,approval_status,tipo,capture_bucket_id)
  values(entry_b,profile,proj,current_date,now()-interval '10 minutes',now()-interval '9 minutes','Teste devolver revisado',60.0/3600,
    'manual','finalizado','aprovado','projeto',bucket_b);
  delete from private.device_capture_write_context where transaction_id=txid_current();
  delete from private.activity_bucket_sync_context where transaction_id=txid_current();

  perform private.devolver_registro_para_revisao(entry_b);

  if exists(select 1 from apontamentos where id=entry_b) then
    raise exception 'FAIL (B): apontamento deveria ter sido removido';
  end if;
  if exists(
    select 1 from activity_capture_segments
    where context_key='test:devolver-revisado-'||entry_b and (projeto_id is not null or review_projeto_id is not null)
  ) then raise exception 'FAIL (B): segmento classificado na revisão deveria ter voltado a pendente'; end if;

  create temp table resultado_teste as select true as passou;
end $$;

select passou,'PASS: devolver solta tanto escopo direto do agente quanto classificação da revisão' as resultado from resultado_teste;

rollback;
