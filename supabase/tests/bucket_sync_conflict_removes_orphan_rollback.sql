-- Regressão: depois do fix em 20261023170500_fix_bucket_sync_unique_violation.sql,
-- um conflito de destino (unique_violation) já reclassificava os segmentos e
-- liberava o bucket antigo (apontamento_id/registered_at = null) -- mas deixava o
-- apontamento que disparou a edição ainda com capture_bucket_id apontando para
-- esse bucket agora sem dono. Esse apontamento perdeu função (suas horas já
-- foram garantidas pelos segmentos reclassificados, que a próxima reconciliação
-- funde no bucket de destino já existente), mas reconcile_activity_segments_for()
-- só itera sobre buckets, nunca sobre apontamentos com capture_bucket_id órfão --
-- então ele ficava para sempre, aparecendo como atividade duplicada na revisão, e
-- eventualmente disparando "duplicate key value violates unique constraint
-- apontamentos_capture_bucket_id_key" quando algo tentava vincular um apontamento
-- novo àquele mesmo bucket. Reproduzido e corrigido com dados reais em produção
-- (profile 098a94c9-3eba-4767-a958-556a82291869, 2026-10-23, 17 contextos
-- afetados; ver 20261023190000_fix_bucket_sync_orphaned_conflict_entry.sql).
--
-- Mesmo cenário de conflito do teste bucket_sync_unique_violation_rollback.sql,
-- mas verificando explicitamente que o apontamento conflitante é removido, não só
-- que o bucket é liberado. Tudo dentro de uma transação revertida; não grava nada.
begin;

do $$
declare
  profile uuid; device uuid; proj uuid;
  bucket_a uuid; entry_a uuid; bucket_b uuid; entry_b uuid;
begin
  select profile_id,device_id into profile,device from public.capture_devices limit 1;
  if profile is null then raise exception 'Nenhum capture_device disponível pra testar'; end if;
  select id into proj from public.projetos where created_by=profile limit 1;
  if proj is null then raise exception 'Nenhum projeto disponível pra testar'; end if;
  perform set_config('request.jwt.claim.sub',profile::text,true);
  perform set_config('request.jwt.claim.role','authenticated',true);

  bucket_a:=gen_random_uuid(); entry_a:=gen_random_uuid();
  bucket_b:=gen_random_uuid(); entry_b:=gen_random_uuid();

  -- Bucket A: registrado manualmente, sem projeto/cliente/empresa ainda.
  insert into private.device_capture_write_context values(txid_current(),profile,device);
  insert into public.project_activity_buckets(id,profile_id,device_id,day,context_key,review_label,
    accounted_seconds,apontamento_id,registered_at,review_start_at,review_end_at)
  values(bucket_a,profile,device,current_date,'test:merge-conflict-orphan','Teste A',300,entry_a,now(),now()-interval '20 minutes',now()-interval '10 minutes');
  insert into private.record_edit_write_context values(txid_current(),entry_a,profile);
  insert into public.apontamentos(id,profile_id,data,hora_inicio,hora_fim,descricao,horas_gastas,
    modo,status,approval_status,tipo,capture_bucket_id)
  values(entry_a,profile,current_date,now()-interval '20 minutes',now()-interval '10 minutes','Teste A',300.0/3600,
    'manual','finalizado','aprovado','interno',bucket_a);
  delete from private.device_capture_write_context where transaction_id=txid_current();
  delete from private.record_edit_write_context where transaction_id=txid_current();

  -- Bucket B: já existe com o MESMO context_key, já classificado pro projeto.
  insert into private.device_capture_write_context values(txid_current(),profile,device);
  insert into public.project_activity_buckets(id,profile_id,device_id,day,context_key,review_label,
    accounted_seconds,projeto_id,apontamento_id,review_start_at,review_end_at)
  values(bucket_b,profile,device,current_date,'test:merge-conflict-orphan','Teste B',600,proj,entry_b,now()-interval '5 minutes',now());
  insert into private.activity_bucket_sync_context(transaction_id,profile_id,bucket_id,apontamento_id)
  values(txid_current(),profile,bucket_b,entry_b);
  insert into public.apontamentos(id,profile_id,projeto_id,data,hora_inicio,hora_fim,descricao,horas_gastas,
    modo,status,approval_status,tipo,capture_bucket_id)
  values(entry_b,profile,proj,current_date,now()-interval '5 minutes',now(),'Teste B',600.0/3600,
    'manual','finalizado','aprovado','projeto',bucket_b);
  delete from private.device_capture_write_context where transaction_id=txid_current();
  delete from private.activity_bucket_sync_context where transaction_id=txid_current();

  -- Reclassifica A pro MESMO destino de B: força o unique_violation na trigger.
  insert into private.record_edit_write_context values(txid_current(),entry_a,profile);
  update public.apontamentos set projeto_id=proj where id=entry_a;
  delete from private.record_edit_write_context where transaction_id=txid_current();

  if exists(select 1 from public.apontamentos where id=entry_a) then
    raise exception 'FAIL: apontamento conflitante deveria ter sido removido, não deixado pendurado no bucket liberado';
  end if;
  if (select apontamento_id from public.project_activity_buckets where id=bucket_a) is not null then
    raise exception 'FAIL: bucket A deveria ter sido liberado (apontamento_id null) após o conflito';
  end if;

  -- A reconciliação do dia tem que rodar sem erro e sem deixar back-reference quebrada.
  perform private.reconcile_activity_segments_for(profile,device,array[current_date]);

  if exists(
    select 1 from public.apontamentos a join public.project_activity_buckets b on b.id=a.capture_bucket_id
    where a.profile_id=profile and b.context_key='test:merge-conflict-orphan' and b.apontamento_id is distinct from a.id
  ) then raise exception 'FAIL: ficou back-reference quebrada após a reconciliação'; end if;

  create temp table resultado_teste as select true as passou;
end $$;

select passou,'PASS: conflito de destino remove o apontamento sem função em vez de deixá-lo pendurado' as resultado from resultado_teste;

rollback;
