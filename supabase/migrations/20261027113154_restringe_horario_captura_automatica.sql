-- Produto (pedido do usuário, 2026-10-27): para um registro vindo da captura
-- automática do agente (capture_bucket_id preenchido), a edição direta (sem
-- passar por editar_registro_completo) deve permitir só descrição, projeto,
-- cliente e empresa. O ramo "titular ajustando janela de horário e/ou
-- classificação" de checar_acesso_apontamento() também liberava hora_inicio e
-- hora_fim (contanto que a duração total não mudasse) para QUALQUER registro
-- aprovado, captura automática ou manual. O horário de um registro de captura
-- é derivado da continuidade real capturada pelo agente (um registro começa
-- exatamente onde o anterior termina, com pausas refletindo períodos sem
-- atividade detectada); editá-lo direto quebraria essa continuidade sem
-- deixar rastro na trilha de auditoria.
--
-- Fix: quando capture_bucket_id está preenchido, hora_inicio/hora_fim saem da
-- lista de campos livres desse ramo -- mudá-los passa a cair no "Reabra o
-- registro aprovado antes de editar" (ainda sem um caminho auditado dedicado,
-- já que não faz sentido editar manualmente um horário derivado da captura).
-- Para um registro manual (sem captura por trás), início/fim continuam livres
-- aqui, sem mudança de comportamento.
create or replace function public.checar_acesso_apontamento()
 returns trigger
 language plpgsql
 set search_path to ''
as $function$
declare project_client uuid; reviewer boolean; daily public.activity_daily; bucket public.project_activity_buckets; campos_livres text[];
begin
 if private.can_write_record(new.id,new.profile_id) then return new;end if;
 if private.is_device_bucket_sync(to_jsonb(new),case when tg_op='UPDATE' then to_jsonb(old) else null end) then return new;end if;
 if auth.uid() is null or private.current_role() is null then
  raise exception 'Usuário sem acesso ativo';
 end if;
 if (tg_op='INSERT' and new.capture_bucket_id is not null)
    or (tg_op='UPDATE' and new.capture_bucket_id is distinct from old.capture_bucket_id) then
  if not private.can_sync_project_bucket(new.id,new.capture_bucket_id) then
   raise exception 'Fonte de captura só pode ser vinculada pelo sincronizador'; end if;
 end if;
 if tg_op='UPDATE' and old.capture_bucket_id is not null
    and not private.can_sync_project_bucket(old.id,old.capture_bucket_id)
    and row(new.modo,new.status,new.approval_status)
       is distinct from row(old.modo,old.status,old.approval_status) then
  raise exception 'Registro calculado pelo bucket não pode ser reaberto ou reclassificado';
 end if;
 if tg_op='UPDATE' then
  if new.profile_id is distinct from old.profile_id then raise exception 'Titular não pode ser alterado'; end if;
  reviewer:=private.can_review_user(old.profile_id);
  -- Preserve the event/client consistency rule already present in production.
  if new.evento_id is not null then
   select cliente_id into project_client from public.eventos where id=new.evento_id;
   if not found then raise exception 'Evento inexistente';
   elsif new.cliente_id<>project_client then raise exception 'Cliente não corresponde ao evento'; end if;
  end if;

  if private.can_edit_activity_record(old.id)
     and old.profile_id=auth.uid() and old.approval_status='aprovado'
     and new.approval_status=old.approval_status and new.status=old.status and new.modo=old.modo
     and new.data=old.data and new.horas_gastas=old.horas_gastas
     and new.hora_inicio is not distinct from old.hora_inicio and new.hora_fim is not distinct from old.hora_fim
     and new.timer_session_id is not distinct from old.timer_session_id and new.capture_bucket_id is not distinct from old.capture_bucket_id
     and (to_jsonb(new)-array['descricao','detalhe','projeto_id','cliente_id','empresa_id','tipo','updated_at'])=(to_jsonb(old)-array['descricao','detalhe','projeto_id','cliente_id','empresa_id','tipo','updated_at'])
  then return new; end if;
  if old.approval_status='aprovado' then
   -- Transaction capability: only legacy capture reduction, preserving review.
   if private.can_adjust_timer_entry(old.id)
      and old.profile_id=auth.uid() and old.timer_session_id is null
      and old.capture_bucket_id is null and old.modo='manual' and old.status='finalizado'
      and new.horas_gastas>=0 and new.horas_gastas<=old.horas_gastas
      and (to_jsonb(new)-array['horas_gastas','updated_at'])
          = (to_jsonb(old)-array['horas_gastas','updated_at']) then return new; end if;
   -- The approved manual timer must match the receipt updated by this RPC.
   if private.can_adjust_timer_entry(old.id) and old.profile_id=auth.uid()
      and old.timer_session_id is not null and old.modo='ponto' and old.status='finalizado'
      and (to_jsonb(new)-array['hora_inicio','hora_fim','horas_gastas','data','timer_seconds','updated_at'])
          = (to_jsonb(old)-array['hora_inicio','hora_fim','horas_gastas','data','timer_seconds','updated_at'])
      and exists(select 1 from public.project_timer_sessions s where s.id=old.timer_session_id
       and s.profile_id=auth.uid() and s.started_at=new.hora_inicio and s.stopped_at=new.hora_fim
       and abs(new.horas_gastas-s.total_seconds/3600)<0.00000001
       and new.data=(s.started_at at time zone 'America/Sao_Paulo')::date)
   then return new; end if;
   -- Preserva a sincronização da coleta automática já permitida pela função vigente.
   select * into daily from public.activity_daily where apontamento_id=old.id;
   if found and old.profile_id=auth.uid() and daily.profile_id=auth.uid()
      and new.horas_gastas>=old.horas_gastas
      and abs(new.horas_gastas-daily.confirmed_seconds/3600)<0.00000001
      and new.descricao=daily.review_label and new.data=daily.day
      and (to_jsonb(new)-array['horas_gastas','descricao','updated_at'])
          = (to_jsonb(old)-array['horas_gastas','descricao','updated_at']) then return new; end if;
   -- Only a private transaction capability may synchronize a V2 bucket. The
   -- bucket's own hora_inicio/hora_fim (review_start_at/review_end_at) keep
   -- advancing every sync cycle along with horas_gastas -- excluded here the
   -- same way horas_gastas/descricao already were, matching the analogous fix
   -- already applied to the device-sync path in is_device_bucket_sync().
   select * into bucket from public.project_activity_buckets where id=old.capture_bucket_id
    and apontamento_id=old.id and profile_id=auth.uid();
   if found and private.can_sync_project_bucket(old.id,bucket.id)
      and new.profile_id=auth.uid() and new.projeto_id=bucket.projeto_id
      and new.data=bucket.day and new.descricao=bucket.review_label
      and abs(new.horas_gastas-bucket.accounted_seconds/3600)<0.00000001
      and (to_jsonb(new)-array['horas_gastas','descricao','hora_inicio','hora_fim','updated_at'])
          = (to_jsonb(old)-array['horas_gastas','descricao','hora_inicio','hora_fim','updated_at'])
   then return new; end if;
   -- Exceção: titular ajustando destino/descrição de um registro já aprovado.
   -- Duração e data não entram aqui (exigem editar_registro_completo, auditado).
   -- Horário de início/fim também não entram mais quando o registro veio da
   -- captura automática (capture_bucket_id): esse horário é derivado da
   -- continuidade real capturada pelo agente, editá-lo direto quebraria essa
   -- continuidade sem deixar rastro. Para um registro manual (sem captura por
   -- trás), início/fim continuam livres aqui -- ajustar o relógio sem mudar o
   -- total não tem o mesmo risco de reescrever evidência de captura.
   campos_livres:=case when old.capture_bucket_id is not null
     then array['empresa_id','cliente_id','tipo','projeto_id','descricao','detalhe']
     else array['hora_inicio','hora_fim','empresa_id','cliente_id','tipo','projeto_id','descricao','detalhe']
   end;
   if new.profile_id=auth.uid()
      and new.approval_status=old.approval_status
      and (to_jsonb(new)-campos_livres) is not distinct from (to_jsonb(old)-campos_livres)
   then
    if new.horas_gastas is null or new.horas_gastas<=0 then raise exception 'Informe uma duração maior que zero'; end if;
    if nullif(trim(new.descricao),'') is null then raise exception 'Informe a atividade'; end if;
    if (new.hora_inicio is null)<>(new.hora_fim is null) then raise exception 'Informe início e fim juntos'; end if;
    if new.hora_inicio is not null and new.hora_fim<=new.hora_inicio
     then raise exception 'O fim precisa ser depois do início'; end if;
    new.reviewed_by:=old.reviewed_by;new.reviewed_at:=old.reviewed_at;new.rejection_reason:=old.rejection_reason;
   elsif private.current_role()<>'admin' or new.approval_status<>'rascunho' or
      (to_jsonb(new)-array['approval_status','reviewed_by','reviewed_at','rejection_reason'])
      is distinct from (to_jsonb(old)-array['approval_status','reviewed_by','reviewed_at','rejection_reason'])
   then raise exception 'Reabra o registro aprovado antes de editar';
   else
    new.reviewed_by:=null; new.reviewed_at:=null; new.rejection_reason:=null;
   end if;
  elsif new.approval_status in ('aprovado','rejeitado') and new.approval_status is distinct from old.approval_status then
   if not reviewer or old.approval_status<>'enviado' then raise exception 'Revisão não autorizada'; end if;
   if (to_jsonb(new)-array['approval_status','reviewed_by','reviewed_at','rejection_reason'])
      is distinct from (to_jsonb(old)-array['approval_status','reviewed_by','reviewed_at','rejection_reason'])
   then raise exception 'Revisão não pode alterar os dados da atividade'; end if;
   if new.approval_status='rejeitado' and nullif(trim(new.rejection_reason),'') is null
   then raise exception 'Informe o motivo da rejeição'; end if;
   new.reviewed_by:=auth.uid();new.reviewed_at:=now();
  else
   if old.approval_status='enviado' and not (private.can_adjust_timer_entry(old.id)
      and old.profile_id=auth.uid() and old.timer_session_id is null
      and old.capture_bucket_id is null and old.modo='manual' and old.status='finalizado'
      and new.horas_gastas>=0 and new.horas_gastas<=old.horas_gastas
      and (to_jsonb(new)-array['horas_gastas','updated_at'])
          = (to_jsonb(old)-array['horas_gastas','updated_at'])) then raise exception 'Registro enviado está bloqueado para edição'; end if;
   if new.profile_id<>auth.uid() and private.current_role()<>'admin' then raise exception 'Somente o titular ou administrador pode editar'; end if;
   if new.approval_status not in ('rascunho','enviado','rejeitado') then raise exception 'Transição inválida'; end if;
   new.reviewed_by:=old.reviewed_by;new.reviewed_at:=old.reviewed_at;new.rejection_reason:=old.rejection_reason;
  end if;
 else
  new.reviewed_by:=null;new.reviewed_at:=null;new.rejection_reason:=null;
 end if;
 if new.approval_status='enviado' and new.status<>'finalizado' then raise exception 'Finalize antes de enviar'; end if;
 -- Approval-only updates must not SELECT a project hidden from the reviewer.
 if new.projeto_id is not null and (tg_op='INSERT' or new.projeto_id is distinct from old.projeto_id) then
  select cliente_id into project_client from public.projetos where id=new.projeto_id;
  if not found then raise exception 'Projeto inexistente ou sem acesso'; end if;
  if project_client is not null then
   if new.cliente_id is null then new.cliente_id:=project_client;
   elsif new.cliente_id<>project_client then raise exception 'Cliente não corresponde ao projeto'; end if;
  end if;
 end if;
 if new.cliente_id is not null and not private.can_read_client(new.cliente_id) then raise exception 'Cliente sem acesso'; end if;
 return new;
end
$function$;
