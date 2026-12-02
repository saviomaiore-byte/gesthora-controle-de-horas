-- Regressão: checar_acesso_apontamento() tem um ramo paralelo ao de
-- is_device_bucket_sync() para o caminho do NAVEGADOR (auth.uid() setado, sem
-- device_capture_write_context) -- usado por confirm_v2_project_activity() e
-- devolver_registro_para_revisao(), que chamam reconcile_activity_segments_for()
-- para o dia inteiro sem o "crachá" de dispositivo. Esse ramo (via
-- can_sync_project_bucket) excluía da comparação antes/depois só
-- {horas_gastas,descricao,updated_at} -- sem hora_inicio/hora_fim, que a
-- reconciliação também altera a cada ciclo conforme o timer avança (mesma causa
-- raiz do fix em is_device_bucket_sync, 20261023130435, só que no ramo web).
-- Resultado: qualquer "Registrar o tempo" ou "Devolver para revisão" que
-- reconciliasse o dia inteiro e encontrasse OUTRO bucket já registrado cujo
-- horário tivesse avançado desde o último sync do agente abortava com "Reabra
-- o registro aprovado antes de editar" -- intermitente, dependendo de quanto
-- tempo passou entre o último sync e o clique do usuário. Reproduzido com
-- dados reais em produção (profile 098a94c9-3eba-4767-a958-556a82291869,
-- 2026-10-23, toast "Não foi possível registrar o tempo"). Corrigido em
-- 20261023200000_fix_web_bucket_sync_allows_timer_progress.sql.
--
-- Mesmo cenário do teste device_bucket_sync_timer_progress_rollback.sql, mas
-- pelo caminho do navegador: activity_bucket_sync_context populado (como
-- reconcile_activity_segments_for sempre faz), SEM device_capture_write_context,
-- com JWT de usuário simulado. Tudo dentro de uma transação revertida; não
-- grava nada.
begin;

do $$
declare
  profile uuid; device uuid; bucket uuid; entry uuid; proj uuid; cid uuid;
begin
  select profile_id,device_id into profile,device from public.capture_devices limit 1;
  if profile is null then raise exception 'Nenhum capture_device disponível pra testar'; end if;
  select id,cliente_id into proj,cid from public.projetos where created_by=profile and cliente_id is null limit 1;
  if proj is null then raise exception 'Nenhum projeto sem cliente disponível pra testar'; end if;
  perform set_config('request.jwt.claim.sub',profile::text,true);
  perform set_config('request.jwt.claim.role','authenticated',true);

  bucket:=gen_random_uuid(); entry:=gen_random_uuid();

  -- Primeiro ciclo: como reconcile_activity_segments_for monta na primeira vez.
  insert into private.device_capture_write_context values(txid_current(),profile,device);
  insert into public.project_activity_buckets(id,profile_id,device_id,day,context_key,review_label,
    accounted_seconds,projeto_id,apontamento_id,review_start_at,review_end_at)
  values(bucket,profile,device,current_date,'test:web-timer-progress-'||entry,'Teste progresso web',
    600,proj,entry,now()-interval '10 minutes',now());
  insert into private.activity_bucket_sync_context(transaction_id,profile_id,bucket_id,apontamento_id)
  values(txid_current(),profile,bucket,entry);
  insert into public.apontamentos(id,profile_id,cliente_id,projeto_id,data,hora_inicio,hora_fim,descricao,horas_gastas,
    modo,status,approval_status,tipo,capture_bucket_id)
  values(entry,profile,cid,proj,current_date,now()-interval '10 minutes',now(),'Teste progresso web',600.0/3600,
    'manual','finalizado','aprovado','projeto',bucket);
  delete from private.device_capture_write_context where transaction_id=txid_current();
  delete from private.activity_bucket_sync_context where transaction_id=txid_current();

  -- Segundo ciclo: via reconcile_activity_segments_for chamado SEM
  -- device_capture_write_context (exatamente como confirm_v2_project_activity/
  -- devolver_registro_para_revisao fazem ao reconciliar o dia inteiro), com o
  -- tempo tendo avançado -- hora_fim precisa mudar. Antes do fix, este UPDATE
  -- sempre abortava com "Reabra o registro aprovado antes de editar".
  update public.project_activity_buckets set accounted_seconds=900,review_end_at=now()+interval '5 minutes'
   where id=bucket;
  insert into private.activity_bucket_sync_context(transaction_id,profile_id,bucket_id,apontamento_id)
  values(txid_current(),profile,bucket,entry);
  update public.apontamentos set horas_gastas=900.0/3600,hora_fim=now()+interval '5 minutes'
   where id=entry and profile_id=profile and capture_bucket_id=bucket;
  if not found then raise exception 'FAIL: UPDATE do caminho web com hora_fim avançado não encontrou/foi rejeitado'; end if;
  delete from private.activity_bucket_sync_context where transaction_id=txid_current();

  create temp table resultado_teste as select true as passou;
end $$;

select passou,'PASS: reconciliação via caminho web não rejeita hora_fim avançado de outro bucket' as resultado from resultado_teste;

rollback;
