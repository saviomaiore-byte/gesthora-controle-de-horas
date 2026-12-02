begin;

-- Fase 4 (tela de revisão): ação "Alterar" do spec — reclassificar o destino
-- de um apontamento já aprovado, incluindo vincular/desvincular um projeto,
-- não só trocar entre cliente/empresa/interno (que checar_acesso_apontamento
-- já permitia desde private_projects_03_segments.sql). Sem isso, um contexto
-- detectado automaticamente e confirmado como "interno" nunca poderia ganhar
-- um projeto depois, mesmo que o usuário perceba isso só mais tarde.
--
-- O gatilho roda em toda escrita em apontamentos independente de quem
-- escreve (SECURITY DEFINER não o contorna), então a trigger function
-- precisa mesmo ser ajustada — não dá para resolver só com uma RPC nova.
CREATE OR REPLACE FUNCTION public.checar_acesso_apontamento()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare project_client uuid; reviewer boolean; daily public.activity_daily; bucket public.project_activity_buckets;
begin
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
    and row(new.projeto_id,new.data,new.modo,new.status,new.approval_status,new.horas_gastas,new.descricao)
       is distinct from row(old.projeto_id,old.data,old.modo,old.status,old.approval_status,old.horas_gastas,old.descricao) then
  raise exception 'Registro calculado pelo bucket não pode ser reaberto ou reclassificado';
 end if;
 if tg_op='UPDATE' then
  if new.profile_id is distinct from old.profile_id then raise exception 'Titular não pode ser alterado'; end if;
  reviewer:=private.can_review_user(old.profile_id);
  if old.approval_status='aprovado' then
   -- Preserva a sincronização da coleta automática já permitida pela função vigente.
   select * into daily from public.activity_daily where apontamento_id=old.id;
   if found and old.profile_id=auth.uid() and daily.profile_id=auth.uid()
      and new.horas_gastas>=old.horas_gastas
      and abs(new.horas_gastas-daily.confirmed_seconds/3600)<0.00000001
      and new.descricao=daily.review_label and new.data=daily.day
      and (to_jsonb(new)-array['horas_gastas','descricao','updated_at'])
          = (to_jsonb(old)-array['horas_gastas','descricao','updated_at']) then return new; end if;
   -- Only a private transaction capability may synchronize a V2 bucket.
   select * into bucket from public.project_activity_buckets where id=old.capture_bucket_id
    and apontamento_id=old.id and profile_id=auth.uid();
   if found and private.can_sync_project_bucket(old.id,bucket.id)
      and new.profile_id=auth.uid() and new.projeto_id=bucket.projeto_id
      and new.data=bucket.day and new.descricao=bucket.review_label
      and abs(new.horas_gastas-bucket.accounted_seconds/3600)<0.00000001
      and (to_jsonb(new)-array['horas_gastas','descricao','updated_at'])
          = (to_jsonb(old)-array['horas_gastas','descricao','updated_at'])
   then return new; end if;
   -- Exceção: titular ajustando janela de horário e/ou classificação —
   -- projeto_id agora incluído: o destino inteiro (projeto/cliente/empresa/
   -- tipo) pode ser reclassificado depois de aprovado, não só cliente/
   -- empresa/tipo. A derivação/validação do novo projeto acontece mais
   -- abaixo, no bloco incondicional que já existia para INSERT.
   if new.profile_id=auth.uid()
      and new.approval_status=old.approval_status
      and (to_jsonb(new)-array['hora_inicio','hora_fim','horas_gastas','empresa_id','cliente_id','tipo','projeto_id'])
          is not distinct from (to_jsonb(old)-array['hora_inicio','hora_fim','horas_gastas','empresa_id','cliente_id','tipo','projeto_id'])
   then
    if new.horas_gastas is distinct from old.horas_gastas then raise exception 'A duração total não pode mudar; apenas o horário'; end if;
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
   if old.approval_status='enviado' then raise exception 'Registro enviado está bloqueado para edição'; end if;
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
end $function$;

-- Reclassifica um apontamento já aprovado para qualquer destino (projeto,
-- cliente, empresa ou interno), reaproveitando a mesma validação de
-- resolve_activity_destination usada em confirm_daily_activity e
-- allocate_context_time. Mantém activity_daily.projeto_id (a cópia
-- denormalizada que só funções SECURITY DEFINER podem escrever) sincronizado
-- com o apontamento — sem isso o saldo/consistência do dia ficaria obsoleto.
-- Apontamentos derivados de uma alocação já são protegidos à parte por
-- trg_guard_activity_allocation_entry (criado em
-- context_classification_01_rules_allocations.sql): esta função não
-- precisa, e não deve, duplicar aquele bloqueio.
create function private.alterar_destino_apontamento(
  p_apontamento_id uuid, p_projeto_id uuid default null, p_cliente_id uuid default null, p_empresa_id uuid default null
) returns void language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); entry public.apontamentos; dest private.activity_destination;
begin
  if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
  perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
  select * into entry from public.apontamentos
    where id=p_apontamento_id and profile_id=uid and modo='manual' and status='finalizado' and approval_status='aprovado'
    for update;
  if not found then raise exception 'Apontamento não encontrado'; end if;
  dest:=private.resolve_activity_destination(p_projeto_id,p_cliente_id,p_empresa_id);
  update public.apontamentos set projeto_id=p_projeto_id,cliente_id=dest.cliente_id,empresa_id=dest.empresa_id,tipo=dest.tipo
    where id=p_apontamento_id and profile_id=uid;
  update public.activity_daily set projeto_id=p_projeto_id,updated_at=now()
    where apontamento_id=p_apontamento_id and profile_id=uid;
end $$;
revoke all on function private.alterar_destino_apontamento(uuid,uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function private.alterar_destino_apontamento(uuid,uuid,uuid,uuid) to authenticated;
create function public.alterar_destino_apontamento(
  p_apontamento_id uuid, p_projeto_id uuid default null, p_cliente_id uuid default null, p_empresa_id uuid default null
) returns void language sql security invoker set search_path='' as $$
 select private.alterar_destino_apontamento(p_apontamento_id,p_projeto_id,p_cliente_id,p_empresa_id) $$;
revoke all on function public.alterar_destino_apontamento(uuid,uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function public.alterar_destino_apontamento(uuid,uuid,uuid,uuid) to authenticated;
notify pgrst,'reload schema';

commit;
