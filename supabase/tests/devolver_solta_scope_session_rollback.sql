-- Regressão: o fix anterior (devolver_escopo_direto_agente_rollback.sql) soltava
-- o escopo direto do agente zerando só projeto_id do segmento. Um segmento
-- capturado durante uma sessão de escopo de projeto ativa (scope_session_id
-- preenchido) exige projeto_id não-nulo enquanto a sessão existir --
-- activity_capture_segments_check3 e a FK composta pra
-- project_capture_scope_sessions. Soltar só projeto_id sem soltar
-- scope_session_id junto violava o check, surgindo pro usuário como "Não foi
-- possível devolver para a revisão: ... violates check constraint
-- activity_capture_segments_check3". Reproduzido e corrigido com dados reais
-- em produção (profile 098a94c9-3eba-4767-a958-556a82291869, 2026-10-23,
-- contexto app:msedge.exe). Corrigido em
-- 20261023204500_devolver_solta_scope_session.sql.
--
-- Monta um segmento com scope_session_id preenchido (sessão de escopo real) e
-- devolve o apontamento vinculado; o segmento tem que voltar a pendente sem
-- violar nenhum constraint. Tudo dentro de uma transação revertida; não grava
-- nada.
begin;

do $$
declare
  profile uuid; device uuid; proj uuid;
  bucket uuid; entry uuid; session_id uuid;
begin
  select profile_id,device_id into profile,device from public.capture_devices limit 1;
  if profile is null then raise exception 'Nenhum capture_device disponível pra testar'; end if;
  select id into proj from public.projetos where created_by=profile and cliente_id is null limit 1;
  if proj is null then raise exception 'Nenhum projeto sem cliente disponível pra testar'; end if;
  perform set_config('request.jwt.claim.sub',profile::text,true);
  perform set_config('request.jwt.claim.role','authenticated',true);

  bucket:=gen_random_uuid(); entry:=gen_random_uuid(); session_id:=gen_random_uuid();

  insert into public.project_capture_scope_sessions(id,profile_id,device_id,projeto_id,first_seen_at,last_seen_at)
  values(session_id,profile,device,proj,now()-interval '10 minutes',now()-interval '9 minutes');

  insert into public.activity_capture_segments(profile_id,device_id,segment_id,raw_start_at,raw_end_at,
    raw_active_seconds,raw_active_intervals,accounted_intervals,accounted_seconds,
    context_key,context_label,projeto_id,scope_session_id,evidence_captured_at)
  values(profile,device,gen_random_uuid(),now()-interval '10 minutes',now()-interval '9 minutes',
    60,
    tstzmultirange(tstzrange(now()-interval '10 minutes',now()-interval '9 minutes','[)')),
    tstzmultirange(tstzrange(now()-interval '10 minutes',now()-interval '9 minutes','[)')),60,
    'test:devolver-scope-session-'||entry,'Teste devolver com scope session',proj,session_id,now()-interval '9 minutes');

  insert into private.device_capture_write_context values(txid_current(),profile,device);
  insert into public.project_activity_buckets(id,profile_id,device_id,day,context_key,review_label,
    accounted_seconds,projeto_id,apontamento_id,review_start_at,review_end_at)
  values(bucket,profile,device,current_date,'test:devolver-scope-session-'||entry,'Teste devolver com scope session',60,proj,entry,
    now()-interval '10 minutes',now()-interval '9 minutes');
  insert into private.activity_bucket_sync_context(transaction_id,profile_id,bucket_id,apontamento_id)
  values(txid_current(),profile,bucket,entry);
  insert into public.apontamentos(id,profile_id,projeto_id,data,hora_inicio,hora_fim,descricao,horas_gastas,
    modo,status,approval_status,tipo,capture_bucket_id)
  values(entry,profile,proj,current_date,now()-interval '10 minutes',now()-interval '9 minutes','Teste devolver com scope session',60.0/3600,
    'manual','finalizado','aprovado','projeto',bucket);
  delete from private.device_capture_write_context where transaction_id=txid_current();
  delete from private.activity_bucket_sync_context where transaction_id=txid_current();

  perform private.devolver_registro_para_revisao(entry);

  if exists(select 1 from apontamentos where id=entry) then
    raise exception 'FAIL: apontamento deveria ter sido removido';
  end if;
  if exists(
    select 1 from activity_capture_segments
    where context_key='test:devolver-scope-session-'||entry
      and (projeto_id is not null or review_projeto_id is not null or scope_session_id is not null)
  ) then raise exception 'FAIL: segmento com scope_session_id deveria ter voltado a pendente'; end if;

  create temp table resultado_teste as select true as passou;
end $$;

select passou,'PASS: devolver solta scope_session_id junto com projeto_id, sem violar constraint' as resultado from resultado_teste;

rollback;
