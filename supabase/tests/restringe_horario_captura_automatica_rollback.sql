-- Produto (pedido do usuário, 2026-10-27): num registro vindo da captura
-- automática (capture_bucket_id preenchido), a edição direta deve permitir só
-- descrição, projeto, cliente e empresa -- horário de início/fim (mesmo sem
-- mudar a duração total) deixa de ser livre, porque é derivado da
-- continuidade real capturada pelo agente. Registro manual (sem captura por
-- trás) continua com início/fim livres, sem mudança de comportamento.
-- Corrigido em 20261027120000_restringe_horario_captura_automatica.sql.
--
-- Monta um apontamento de captura automática e confirma: descrição edita
-- direto, hora_inicio/hora_fim (mesma duração) é bloqueado. Depois monta um
-- apontamento manual aprovado e confirma que hora_inicio/hora_fim continua
-- livre nele. Tudo dentro de uma transação revertida; não grava nada.
begin;

do $$
declare
  profile uuid; device uuid; proj uuid;
  bucket uuid; entry uuid; entry_manual uuid;
  blocked boolean;
begin
  select profile_id,device_id into profile,device from public.capture_devices limit 1;
  if profile is null then raise exception 'Nenhum capture_device disponível pra testar'; end if;
  select id into proj from public.projetos where created_by=profile and cliente_id is null limit 1;
  if proj is null then raise exception 'Nenhum projeto sem cliente disponível pra testar'; end if;
  perform set_config('request.jwt.claim.sub',profile::text,true);
  perform set_config('request.jwt.claim.role','authenticated',true);

  -- Captura automática: descrição livre, horário bloqueado.
  bucket:=gen_random_uuid(); entry:=gen_random_uuid();
  insert into private.device_capture_write_context values(txid_current(),profile,device);
  insert into public.project_activity_buckets(id,profile_id,device_id,day,context_key,review_label,
    accounted_seconds,projeto_id,apontamento_id,review_start_at,review_end_at)
  values(bucket,profile,device,current_date,'test:edit-restrict-captura-'||entry,'Teste restrição captura',
    600,proj,entry,now()-interval '10 minutes',now());
  insert into private.activity_bucket_sync_context(transaction_id,profile_id,bucket_id,apontamento_id)
  values(txid_current(),profile,bucket,entry);
  insert into public.apontamentos(id,profile_id,projeto_id,data,hora_inicio,hora_fim,descricao,horas_gastas,
    modo,status,approval_status,tipo,capture_bucket_id)
  values(entry,profile,proj,current_date,now()-interval '10 minutes',now(),'Teste restrição captura',600.0/3600,
    'manual','finalizado','aprovado','projeto',bucket);
  delete from private.device_capture_write_context where transaction_id=txid_current();
  delete from private.activity_bucket_sync_context where transaction_id=txid_current();

  update apontamentos set descricao='Novo nome' where id=entry;
  if (select descricao from apontamentos where id=entry)<>'Novo nome' then
    raise exception 'FAIL: descrição deveria continuar editável em registro de captura';
  end if;

  blocked:=false;
  begin
    update apontamentos set hora_inicio=hora_inicio+interval '1 minute',hora_fim=hora_fim+interval '1 minute' where id=entry;
  exception when raise_exception then blocked:=true;
  end;
  if not blocked then raise exception 'FAIL: hora_inicio/hora_fim deveria estar bloqueado em registro de captura';
  end if;

  -- Manual: horário continua livre (sem mudar duração).
  entry_manual:=gen_random_uuid();
  insert into public.apontamentos(id,profile_id,projeto_id,data,hora_inicio,hora_fim,descricao,horas_gastas,
    modo,status,approval_status,tipo)
  values(entry_manual,profile,proj,current_date,now()-interval '10 minutes',now()-interval '8 minutes','Teste manual',120.0/3600,
    'manual','finalizado','aprovado','projeto');

  update apontamentos set hora_inicio=now()-interval '9 minutes',hora_fim=now()-interval '7 minutes' where id=entry_manual;
  if (select hora_inicio from apontamentos where id=entry_manual) is distinct from (now()-interval '9 minutes') then
    raise exception 'FAIL: horário de registro manual deveria continuar livre';
  end if;

  create temp table resultado_teste as select true as passou;
end $$;

select passou,'PASS: captura automática restringe horário, manual continua livre' as resultado from resultado_teste;

rollback;
