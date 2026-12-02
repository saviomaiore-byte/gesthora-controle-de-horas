-- Regressão: sincroniza_destino_bucket_apontamento() só reclassificava segmentos cujo
-- review_projeto_id já estava explicitamente setado igual ao projeto do bucket. Isso
-- nunca batia no caso mais comum -- segmentos ainda na classificação ORIGINAL
-- (review_projeto_id null, projeto_id = destino do bucket), que é como toda atividade
-- recém-capturada chega antes de qualquer reclassificação manual. Reproduzido com dados
-- reais em produção (profile 098a94c9-3eba-4767-a958-556a82291869, 2026-10-23, contexto
-- site:pdf-splitter.empresa.local, 198s presos sob o projeto errado por engano de seleção
-- de projeto ativo): reclassificar o apontamento não movia o tempo nenhum, e quando a
-- reclassificação colidia com um bucket já existente (unique_violation), o apontamento
-- antigo era removido mesmo assim -- o tempo simplesmente sumia e reaparecia sob o
-- projeto errado de novo na próxima reconciliação, parecendo "duplicar" pro usuário.
-- Corrigido em 20261023194500_fix_bucket_sync_segment_match_default_projeto.sql.
--
-- Monta um bucket+apontamento com segmentos NUNCA reclassificados (review_projeto_id
-- null, igual ao estado real de qualquer captura automática), mais um segundo bucket já
-- existente no destino de reclassificação (forçando o conflito de chave única), e
-- reclassifica o primeiro apontamento pro destino do segundo. Tudo dentro de uma
-- transação revertida; não grava nada.
begin;

do $$
declare
  profile uuid; device uuid; proj_a uuid; proj_b uuid;
  bucket_a uuid; entry_a uuid; bucket_b uuid; entry_b uuid;
  seg_seconds numeric;
begin
  select profile_id,device_id into profile,device from public.capture_devices limit 1;
  if profile is null then raise exception 'Nenhum capture_device disponível pra testar'; end if;
  -- Sem cliente vinculado: evita que checar_acesso_apontamento auto-preencha
  -- cliente_id do apontamento e desalinhe o bucket "B" montado manualmente
  -- (que não passa por esse auto-preenchimento) do que o apontamento real teria.
  select id into proj_a from public.projetos where created_by=profile and cliente_id is null limit 1;
  select id into proj_b from public.projetos where created_by=profile and cliente_id is null and id<>proj_a limit 1;
  if proj_a is null or proj_b is null then raise exception 'Preciso de 2 projetos sem cliente disponíveis pra testar'; end if;
  perform set_config('request.jwt.claim.sub',profile::text,true);
  perform set_config('request.jwt.claim.role','authenticated',true);

  bucket_a:=gen_random_uuid(); entry_a:=gen_random_uuid();
  bucket_b:=gen_random_uuid(); entry_b:=gen_random_uuid();

  -- Segmentos reais, NUNCA reclassificados (review_projeto_id null), já no projeto A --
  -- exatamente como uma captura automática chega antes de qualquer edição manual.
  insert into public.activity_capture_segments(profile_id,device_id,segment_id,raw_start_at,raw_end_at,
    raw_active_seconds,raw_active_intervals,accounted_intervals,accounted_seconds,
    context_key,context_label,projeto_id,evidence_captured_at)
  values(profile,device,gen_random_uuid(),now()-interval '10 minutes',now()-interval '9 minutes',
    60,
    tstzmultirange(tstzrange(now()-interval '10 minutes',now()-interval '9 minutes','[)')),
    tstzmultirange(tstzrange(now()-interval '10 minutes',now()-interval '9 minutes','[)')),60,
    'test:never-overridden-'||entry_a,'Teste nunca reclassificado',proj_a,now()-interval '9 minutes');
  seg_seconds:=60;

  insert into private.device_capture_write_context values(txid_current(),profile,device);
  insert into public.project_activity_buckets(id,profile_id,device_id,day,context_key,review_label,
    accounted_seconds,projeto_id,apontamento_id,review_start_at,review_end_at)
  values(bucket_a,profile,device,current_date,'test:never-overridden-'||entry_a,'Teste A',seg_seconds,proj_a,entry_a,
    now()-interval '10 minutes',now()-interval '9 minutes');
  insert into private.activity_bucket_sync_context(transaction_id,profile_id,bucket_id,apontamento_id)
  values(txid_current(),profile,bucket_a,entry_a);
  insert into public.apontamentos(id,profile_id,projeto_id,data,hora_inicio,hora_fim,descricao,horas_gastas,
    modo,status,approval_status,tipo,capture_bucket_id)
  values(entry_a,profile,proj_a,current_date,now()-interval '10 minutes',now()-interval '9 minutes','Teste A',seg_seconds/3600,
    'manual','finalizado','aprovado','projeto',bucket_a);
  delete from private.device_capture_write_context where transaction_id=txid_current();
  delete from private.activity_bucket_sync_context where transaction_id=txid_current();

  -- Bucket B: já existe no MESMO context_key, já classificado pro projeto B (o destino
  -- da reclassificação que vamos forçar).
  insert into private.device_capture_write_context values(txid_current(),profile,device);
  insert into public.project_activity_buckets(id,profile_id,device_id,day,context_key,review_label,
    accounted_seconds,projeto_id,apontamento_id,review_start_at,review_end_at)
  values(bucket_b,profile,device,current_date,'test:never-overridden-'||entry_a,'Teste B',120,proj_b,entry_b,
    now()-interval '5 minutes',now());
  insert into private.activity_bucket_sync_context(transaction_id,profile_id,bucket_id,apontamento_id)
  values(txid_current(),profile,bucket_b,entry_b);
  insert into public.apontamentos(id,profile_id,projeto_id,data,hora_inicio,hora_fim,descricao,horas_gastas,
    modo,status,approval_status,tipo,capture_bucket_id)
  values(entry_b,profile,proj_b,current_date,now()-interval '5 minutes',now(),'Teste B',120.0/3600,
    'manual','finalizado','aprovado','projeto',bucket_b);
  delete from private.device_capture_write_context where transaction_id=txid_current();
  delete from private.activity_bucket_sync_context where transaction_id=txid_current();

  -- Reclassifica A pro projeto B: força o unique_violation E exige que os segmentos
  -- nunca-reclassificados de A sejam movidos pro destino de B.
  insert into private.record_edit_write_context values(txid_current(),entry_a,profile);
  update public.apontamentos set projeto_id=proj_b where id=entry_a;
  delete from private.record_edit_write_context where transaction_id=txid_current();

  if not exists(
    select 1 from public.activity_capture_segments
    where context_key='test:never-overridden-'||entry_a and review_projeto_id=proj_b
  ) then raise exception 'FAIL: segmento nunca reclassificado não foi movido pro novo destino'; end if;

  if exists(select 1 from public.apontamentos where id=entry_a) then
    raise exception 'FAIL: apontamento conflitante deveria ter sido removido';
  end if;

  -- A reconciliação tem que consolidar o tempo de A dentro do bucket B existente, sem erro.
  insert into private.device_capture_write_context values(txid_current(),profile,device);
  perform private.reconcile_activity_segments_for(profile,device,array[current_date]);
  delete from private.device_capture_write_context where transaction_id=txid_current();

  if (select accounted_seconds from public.project_activity_buckets where id=bucket_b) < seg_seconds then
    raise exception 'FAIL: tempo do segmento nunca-reclassificado não foi consolidado no bucket de destino';
  end if;

  create temp table resultado_teste as select true as passou;
end $$;

select passou,'PASS: reclassificar um apontamento nunca editado antes move o tempo pro novo destino' as resultado from resultado_teste;

rollback;
