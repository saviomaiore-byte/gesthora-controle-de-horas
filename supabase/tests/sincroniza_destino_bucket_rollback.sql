-- Regressão: reclassificar o destino (projeto/cliente/empresa) de um
-- apontamento vindo da captura V2 tem que manter o project_activity_buckets
-- que o originou em sincronia — senão a próxima reconciliação do dia
-- encontra o bucket desatualizado e aborta com "Identidade do apontamento
-- diverge do bucket", travando a confirmação de QUALQUER pendência daquele
-- dia, não só a reclassificada. Monta um par bucket+apontamento sintético
-- (mesmo truque de private.activity_bucket_sync_context usado por
-- reconcile_activity_segments_for pra passar pela checagem de
-- "só o sincronizador vincula capture_bucket_id") dentro de uma transação
-- revertida; não grava nada.
begin;

do $$
declare
  profile uuid; device uuid; bucket uuid; entry uuid; manual_entry uuid; proj_a uuid; proj_b uuid;
begin
  select profile_id,device_id into profile,device from public.capture_devices limit 1;
  if profile is null then raise exception 'Nenhum capture_device disponível pra testar'; end if;
  select id into proj_a from public.projetos limit 1;
  if proj_a is null then raise exception 'Nenhum projeto disponível pra testar'; end if;
  proj_b:=null; -- alterna entre um projeto e "interno": não depende de haver um segundo projeto.

  perform set_config('request.jwt.claim.sub',profile::text,true);
  bucket:=gen_random_uuid(); entry:=gen_random_uuid();

  insert into public.project_activity_buckets(id,profile_id,device_id,day,context_key,review_label,
    accounted_seconds,projeto_id,apontamento_id)
  values(bucket,profile,device,current_date,'test:sync-check-'||entry,'Teste de sincronização',600,proj_a,entry);
  insert into private.activity_bucket_sync_context(transaction_id,profile_id,bucket_id,apontamento_id)
  values(txid_current(),profile,bucket,entry);
  insert into public.apontamentos(id,profile_id,projeto_id,data,hora_inicio,hora_fim,descricao,horas_gastas,
    modo,status,approval_status,tipo,capture_bucket_id)
  values(entry,profile,proj_a,current_date,now(),now()+interval '10 minutes','Teste de sincronização',600.0/3600,
    'manual','finalizado','aprovado','projeto',bucket);

  -- Reclassifica pra "interno" (sem projeto): o bucket tem que acompanhar.
  update public.apontamentos set projeto_id=proj_b,tipo='interno' where id=entry;
  if (select projeto_id from public.project_activity_buckets where id=bucket) is not distinct from proj_a then
    raise exception 'FAIL: bucket não acompanhou a troca de projeto do apontamento';
  end if;

  -- Volta pro projeto original: o bucket tem que acompanhar de novo.
  update public.apontamentos set projeto_id=proj_a,tipo='projeto' where id=entry;
  if (select projeto_id from public.project_activity_buckets where id=bucket) is distinct from proj_a then
    raise exception 'FAIL: bucket não voltou ao reclassificar de volta';
  end if;

  -- Apontamento manual (sem capture_bucket_id) não deve ser afetado nem falhar.
  manual_entry:=gen_random_uuid();
  insert into public.apontamentos(id,profile_id,projeto_id,data,hora_inicio,hora_fim,descricao,horas_gastas,
    modo,status,approval_status,tipo)
  values(manual_entry,profile,proj_a,current_date,now(),now()+interval '10 minutes','Manual sem bucket',1,
    'manual','finalizado','aprovado','projeto');
  update public.apontamentos set projeto_id=null,tipo='interno' where id=manual_entry;

  create temp table resultado_teste as select true as passou;
end $$;

select passou,'PASS: bucket sincroniza com o destino do apontamento, manual sem bucket ileso' as resultado from resultado_teste;

rollback;
