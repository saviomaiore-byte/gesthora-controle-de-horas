-- Regressão: devolver_registro_para_revisao() recusava com "Fonte de captura
-- deste registro não foi encontrada entre os segmentos do dia" sempre que
-- nenhum segmento batia com o destino atual do bucket -- incluindo o caso de
-- um bucket "fantasma" (accounted_seconds=0, horas_gastas=0) sobrando de uma
-- reclassificação anterior, que nunca teve segmento nenhum por trás. A UI usa
-- o mesmo ícone de lixeira pra esses fantasmas e pras duplicatas reais, então
-- clicar pra apagar um fantasma visível de 0h dava esse erro em vez de
-- remover. Reproduzido e corrigido com dados reais em produção (profile
-- 098a94c9-3eba-4767-a958-556a82291869, 2026-10-23, contextos app:chatgpt.exe,
-- app:powershell.exe, site:localhost). Corrigido em
-- 20261023210000_devolver_remove_fantasma_sem_segmento.sql.
--
-- Monta um apontamento+bucket fantasma (0h, sem nenhum segmento no dia pra
-- esse destino) e devolve -- tem que remover sem erro. Depois monta um
-- apontamento com horas reais mas também sem segmento correspondente (dado
-- inconsistente de propósito) e confirma que esse caso CONTINUA recusando,
-- pra não mascarar uma inconsistência real. Tudo dentro de uma transação
-- revertida; não grava nada.
begin;

do $$
declare
  profile uuid; device uuid; proj uuid;
  bucket_fantasma uuid; entry_fantasma uuid;
  bucket_orfao uuid; entry_orfao uuid;
  blocked boolean;
begin
  select profile_id,device_id into profile,device from public.capture_devices limit 1;
  if profile is null then raise exception 'Nenhum capture_device disponível pra testar'; end if;
  select id into proj from public.projetos where created_by=profile and cliente_id is null limit 1;
  if proj is null then raise exception 'Nenhum projeto sem cliente disponível pra testar'; end if;
  perform set_config('request.jwt.claim.sub',profile::text,true);
  perform set_config('request.jwt.claim.role','authenticated',true);

  -- Fantasma: bucket com destino mas 0 segundos, apontamento de 0h, nenhum
  -- segmento no dia pra esse context_key.
  bucket_fantasma:=gen_random_uuid(); entry_fantasma:=gen_random_uuid();
  insert into private.device_capture_write_context values(txid_current(),profile,device);
  insert into public.project_activity_buckets(id,profile_id,device_id,day,context_key,review_label,
    accounted_seconds,projeto_id,apontamento_id,review_start_at,review_end_at)
  values(bucket_fantasma,profile,device,current_date,'test:devolver-fantasma-'||entry_fantasma,'Teste fantasma',0,proj,entry_fantasma,
    now()-interval '10 minutes',now()-interval '9 minutes');
  insert into private.activity_bucket_sync_context(transaction_id,profile_id,bucket_id,apontamento_id)
  values(txid_current(),profile,bucket_fantasma,entry_fantasma);
  insert into public.apontamentos(id,profile_id,projeto_id,data,hora_inicio,hora_fim,descricao,horas_gastas,
    modo,status,approval_status,tipo,capture_bucket_id)
  values(entry_fantasma,profile,proj,current_date,now()-interval '10 minutes',now()-interval '9 minutes','Teste fantasma',0,
    'manual','finalizado','aprovado','projeto',bucket_fantasma);
  delete from private.device_capture_write_context where transaction_id=txid_current();
  delete from private.activity_bucket_sync_context where transaction_id=txid_current();

  perform private.devolver_registro_para_revisao(entry_fantasma);

  if exists(select 1 from apontamentos where id=entry_fantasma) then
    raise exception 'FAIL: apontamento fantasma deveria ter sido removido';
  end if;
  if (select apontamento_id from project_activity_buckets where id=bucket_fantasma) is not null then
    raise exception 'FAIL: bucket fantasma deveria ter sido liberado';
  end if;

  -- Órfão genuíno: horas reais (>0) mas sem segmento nenhum pra esse destino --
  -- inconsistência de dados de propósito; continua recusando.
  bucket_orfao:=gen_random_uuid(); entry_orfao:=gen_random_uuid();
  insert into private.device_capture_write_context values(txid_current(),profile,device);
  insert into public.project_activity_buckets(id,profile_id,device_id,day,context_key,review_label,
    accounted_seconds,projeto_id,apontamento_id,review_start_at,review_end_at)
  values(bucket_orfao,profile,device,current_date,'test:devolver-orfao-'||entry_orfao,'Teste órfão',120,proj,entry_orfao,
    now()-interval '10 minutes',now()-interval '8 minutes');
  insert into private.activity_bucket_sync_context(transaction_id,profile_id,bucket_id,apontamento_id)
  values(txid_current(),profile,bucket_orfao,entry_orfao);
  insert into public.apontamentos(id,profile_id,projeto_id,data,hora_inicio,hora_fim,descricao,horas_gastas,
    modo,status,approval_status,tipo,capture_bucket_id)
  values(entry_orfao,profile,proj,current_date,now()-interval '10 minutes',now()-interval '8 minutes','Teste órfão',120.0/3600,
    'manual','finalizado','aprovado','projeto',bucket_orfao);
  delete from private.device_capture_write_context where transaction_id=txid_current();
  delete from private.activity_bucket_sync_context where transaction_id=txid_current();

  blocked:=false;
  begin perform private.devolver_registro_para_revisao(entry_orfao);
  exception when others then blocked:=true; end;
  if not blocked then raise exception 'FAIL: registro com horas reais e sem segmento deveria continuar recusando'; end if;

  create temp table resultado_teste as select true as passou;
end $$;

select passou,'PASS: devolver remove fantasma de 0h, continua recusando órfão com horas reais' as resultado from resultado_teste;

rollback;
