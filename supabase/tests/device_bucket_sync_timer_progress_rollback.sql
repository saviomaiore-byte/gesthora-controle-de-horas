-- Regressão: reconcile_activity_segments_for() atualiza hora_inicio/hora_fim
-- de um apontamento de projeto a cada ciclo de sincronização, conforme o timer
-- de atividade avança (a cada ~5 minutos, enquanto o computador permanece
-- conectado). is_device_bucket_sync() excluía da comparação antes/depois
-- apenas {horas_gastas,descricao,updated_at} -- sem hora_inicio/hora_fim, que
-- esse mesmo caminho de sincronização também altera. Resultado: a primeira
-- sincronização (INSERT) sempre passava, mas QUALQUER UPDATE seguinte do
-- mesmo apontamento caía na checagem de auth.uid() (sempre null nesse
-- caminho, que não carrega JWT de usuário) e abortava com "Usuário sem
-- acesso ativo" -- derrubando toda a transação de
-- ingest_device_activity_segments_v2, não só aquele bucket. Em produção isso
-- travou mais de 1h sem persistir nenhum dado, de qualquer bucket, depois do
-- primeiro ciclo bem-sucedido com uma sessão de projeto ativa (profile
-- 098a94c9-3eba-4767-a958-556a82291869, 2026-10-23). Corrigido em
-- 20261023130800_fix_device_bucket_sync_allows_timer_progress.sql.
--
-- Monta o mesmo par bucket+apontamento sintético que
-- reconcile_activity_segments_for produz, dentro de uma transação revertida;
-- não grava nada. Simula dois ciclos: o INSERT inicial e o UPDATE seguinte
-- com hora_fim avançado, que é exatamente onde a regressão aparecia.
-- (Caminho do sincronizador via device_capture_write_context; o caminho do
-- navegador/RPC web tem a mesma regressão coberta em
-- web_bucket_sync_timer_progress_rollback.sql.)
begin;

do $$
declare
  profile uuid; device uuid; bucket uuid; entry uuid; proj uuid; cid uuid;
begin
  select profile_id,device_id into profile,device from public.capture_devices limit 1;
  if profile is null then raise exception 'Nenhum capture_device disponível pra testar'; end if;
  select id,cliente_id into proj,cid from public.projetos where created_by=profile limit 1;
  if proj is null then raise exception 'Nenhum projeto disponível pra testar'; end if;

  bucket:=gen_random_uuid(); entry:=gen_random_uuid();

  -- Primeiro ciclo: INSERT, igual à primeira sincronização real do dispositivo.
  insert into private.device_capture_write_context values(txid_current(),profile,device);
  insert into public.project_activity_buckets(id,profile_id,device_id,day,context_key,review_label,
    accounted_seconds,projeto_id,apontamento_id,review_start_at,review_end_at)
  values(bucket,profile,device,current_date,'test:timer-progress-'||entry,'Teste de progresso de timer',
    600,proj,entry,now()-interval '10 minutes',now());
  insert into private.activity_bucket_sync_context(transaction_id,profile_id,bucket_id,apontamento_id)
  values(txid_current(),profile,bucket,entry);
  insert into public.apontamentos(id,profile_id,cliente_id,projeto_id,data,hora_inicio,hora_fim,descricao,horas_gastas,
    modo,status,approval_status,tipo,capture_bucket_id)
  values(entry,profile,cid,proj,current_date,now()-interval '10 minutes',now(),'Teste de progresso de timer',600.0/3600,
    'manual','finalizado','aprovado','projeto',bucket);
  delete from private.device_capture_write_context where transaction_id=txid_current();
  delete from private.activity_bucket_sync_context where transaction_id=txid_current();

  -- Segundo ciclo: o timer continuou -- hora_fim avança, exatamente como
  -- reconcile_activity_segments_for faz a cada sincronização real. Antes do
  -- fix, este UPDATE sempre abortava com "Usuário sem acesso ativo".
  update public.project_activity_buckets set accounted_seconds=900,review_end_at=now()+interval '5 minutes'
   where id=bucket;
  insert into private.device_capture_write_context values(txid_current(),profile,device);
  insert into private.activity_bucket_sync_context(transaction_id,profile_id,bucket_id,apontamento_id)
  values(txid_current(),profile,bucket,entry);
  update public.apontamentos set horas_gastas=900.0/3600,hora_fim=now()+interval '5 minutes'
   where id=entry and profile_id=profile and capture_bucket_id=bucket;
  if not found then raise exception 'FAIL: UPDATE do segundo ciclo não encontrou o apontamento'; end if;
  delete from private.device_capture_write_context where transaction_id=txid_current();
  delete from private.activity_bucket_sync_context where transaction_id=txid_current();

  create temp table resultado_teste as select true as passou;
end $$;

select passou,'PASS: UPDATE do sincronizador com hora_fim avançado não é rejeitado' as resultado from resultado_teste;

rollback;
