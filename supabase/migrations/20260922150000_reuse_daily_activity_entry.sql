begin;
alter table public.activity_daily add column apontamento_id uuid unique references public.apontamentos(id) on delete restrict, add column projeto_id uuid references public.projetos(id) on delete restrict;
create or replace function public.checar_acesso_apontamento() returns trigger
language plpgsql security invoker set search_path='' as $$
declare project_client uuid; reviewer boolean; daily public.activity_daily;
begin
 if auth.uid() is null or private.current_role() is null then raise exception 'Usuário sem acesso ativo'; end if;
 if tg_op='UPDATE' then
  if new.profile_id is distinct from old.profile_id then raise exception 'Titular não pode ser alterado'; end if;
  reviewer:=private.can_review_user(old.profile_id);
  if old.approval_status='aprovado' then
   select * into daily from public.activity_daily where apontamento_id=old.id;
   if found and old.profile_id=auth.uid() and daily.profile_id=auth.uid()
      and new.horas_gastas>=old.horas_gastas
      and abs(new.horas_gastas-daily.confirmed_seconds/3600)<0.00000001
      and new.descricao=daily.review_label and new.data=daily.day
      and (to_jsonb(new)-array['horas_gastas','descricao','updated_at'])
          = (to_jsonb(old)-array['horas_gastas','descricao','updated_at']) then return new; end if;
   if private.current_role()<>'admin' or new.approval_status<>'rascunho' or
      (to_jsonb(new)-array['approval_status','reviewed_by','reviewed_at','rejection_reason'])
      is distinct from (to_jsonb(old)-array['approval_status','reviewed_by','reviewed_at','rejection_reason'])
   then raise exception 'Reabra o registro aprovado antes de editar'; end if;
   new.reviewed_by:=null; new.reviewed_at:=null; new.rejection_reason:=null;
  elsif new.approval_status in ('aprovado','rejeitado') and new.approval_status is distinct from old.approval_status then
   if not reviewer or old.approval_status<>'enviado' then raise exception 'Revisão não autorizada'; end if;
   if (to_jsonb(new)-array['approval_status','reviewed_by','reviewed_at','rejection_reason'])
      is distinct from (to_jsonb(old)-array['approval_status','reviewed_by','reviewed_at','rejection_reason'])
   then raise exception 'Revisão não pode alterar os dados da atividade'; end if;
   if new.approval_status='rejeitado' and nullif(trim(new.rejection_reason),'') is null then raise exception 'Informe o motivo da rejeição'; end if;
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
 if new.projeto_id is not null then
  select cliente_id into project_client from public.projetos where id=new.projeto_id;
  if project_client is null then raise exception 'Projeto inexistente ou sem acesso'; end if;
  if new.cliente_id is null then new.cliente_id:=project_client;
  elsif new.cliente_id<>project_client then raise exception 'Cliente não corresponde ao projeto'; end if;
 end if;
 if new.cliente_id is not null and not private.can_read_client(new.cliente_id) then raise exception 'Cliente sem acesso'; end if;
 return new;
end $$;
create or replace function public.confirm_daily_activity(p_day date,p_context_key text,p_title text,p_projeto_id uuid default null)
returns uuid language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); activity public.activity_daily; clean_title text:=nullif(btrim(p_title),''); project_client uuid; entry_id uuid;
begin
 if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
 if p_day is null or p_context_key is null or clean_title is null or length(clean_title)>160 then raise exception 'Título inválido'; end if;
 select * into activity from public.activity_daily where profile_id=uid and day=p_day and context_key=p_context_key for update;
 if not found then raise exception 'Registro diário não encontrado'; end if;
 if activity.detected_seconds<=activity.confirmed_seconds then raise exception 'Não há tempo novo para confirmar'; end if;
 if activity.apontamento_id is not null then
  if p_projeto_id is distinct from activity.projeto_id then raise exception 'Projeto já definido para este apontamento'; end if;
  update public.activity_daily set confirmed_seconds=detected_seconds,review_label=clean_title,updated_at=now()
   where profile_id=uid and day=p_day and context_key=p_context_key;
  update public.apontamentos set horas_gastas=activity.detected_seconds/3600,descricao=clean_title
   where id=activity.apontamento_id and profile_id=uid and data=p_day and approval_status='aprovado';
  if not found then raise exception 'Apontamento oficial não encontrado'; end if;
  return activity.apontamento_id;
 end if;
 if p_projeto_id is not null then
  if not private.can_read_project(p_projeto_id) then raise exception 'Projeto sem acesso'; end if;
  select cliente_id into project_client from public.projetos where id=p_projeto_id and status='em_andamento';
  if project_client is null then raise exception 'Projeto indisponível'; end if;
 end if;
 insert into public.apontamentos(profile_id,cliente_id,projeto_id,data,descricao,horas_gastas,modo,status,approval_status,tipo)
 values(uid,project_client,p_projeto_id,p_day,clean_title,activity.detected_seconds/3600,'manual','finalizado','aprovado',
  case when p_projeto_id is null then 'interno' else 'projeto' end)
 returning id into entry_id;
 update public.activity_daily set confirmed_seconds=detected_seconds,review_label=clean_title,
  apontamento_id=entry_id,projeto_id=p_projeto_id,updated_at=now()
 where profile_id=uid and day=p_day and context_key=p_context_key;
 return entry_id;
end $$;
commit;

