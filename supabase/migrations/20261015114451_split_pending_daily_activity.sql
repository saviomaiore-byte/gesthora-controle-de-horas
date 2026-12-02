begin;

alter table public.activity_capture_splits
 add column target_day date,
 add column target_start_at timestamptz,
 add column target_end_at timestamptz;

create function private.split_pending_daily_activity(
 p_day date,p_target_day date,p_context_key text,p_request_id uuid,p_title text,p_detail text,p_seconds numeric,
 p_inicio timestamptz,p_fim timestamptz,p_projeto_id uuid,p_cliente_id uuid,p_empresa_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $function$
declare
 uid uuid:=auth.uid(); daily public.activity_daily; existing public.activity_capture_splits;
 destination private.activity_destination; child_id uuid:=gen_random_uuid(); remaining_seconds numeric;
 clean_title text:=nullif(btrim(p_title),''); clean_detail text:=nullif(btrim(p_detail),'');
begin
 if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
 if p_day is null or p_target_day is null or nullif(btrim(p_context_key),'') is null or length(p_context_key)>180
  or p_request_id is null or clean_title is null or length(clean_title)>160
  or length(coalesce(clean_detail,''))>2000 or p_seconds is null or p_seconds<=0
  or p_seconds>='Infinity'::numeric then raise exception 'Dados da divisão inválidos'; end if;
 if (p_inicio is null) is distinct from (p_fim is null) or (p_inicio is not null and (p_fim<=p_inicio
  or (p_inicio at time zone 'America/Sao_Paulo')::date<>p_target_day
  or (p_fim at time zone 'America/Sao_Paulo')::date<>p_target_day)) then
  raise exception 'Horário inválido para a data do registro';
 end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
 select * into existing from public.activity_capture_splits where profile_id=uid and request_id=p_request_id for update;
 if found then
  if existing.day<>p_day or existing.context_key<>p_context_key or existing.title<>clean_title
   or existing.detail is distinct from clean_detail or existing.seconds<>p_seconds
   or existing.target_day is distinct from p_target_day
   or existing.target_start_at is distinct from p_inicio or existing.target_end_at is distinct from p_fim
   or existing.projeto_id is distinct from p_projeto_id or existing.cliente_id is distinct from p_cliente_id
   or existing.empresa_id is distinct from p_empresa_id then raise exception 'Identificador de divisão já usado com outros dados'; end if;
  select detected_seconds into remaining_seconds from public.activity_daily
   where profile_id=uid and day=p_day and context_key=p_context_key;
  return jsonb_build_object('request_id',existing.request_id,'child_entry_id',existing.child_entry_id,
   'split_seconds',existing.seconds,'remaining_seconds',coalesce(remaining_seconds,0));
 end if;
 select * into daily from public.activity_daily
  where profile_id=uid and day=p_day and context_key=p_context_key for update;
 if not found then raise exception 'Atividade pendente não encontrada'; end if;
 if exists(select 1 from public.project_activity_buckets where profile_id=uid and day=p_day)
  or exists(select 1 from public.activity_allocations where profile_id=uid and day=p_day and context_key=p_context_key) then
  raise exception 'Esta atividade usa outro fluxo de captura e não pode ser dividida aqui';
 end if;
 if p_seconds>daily.detected_seconds-daily.confirmed_seconds then
  raise exception 'A divisão não pode ultrapassar o tempo pendente disponível'; end if;
 destination:=private.resolve_activity_destination(p_projeto_id,p_cliente_id,p_empresa_id);
 remaining_seconds:=daily.detected_seconds-p_seconds;
 insert into public.activity_capture_splits(profile_id,request_id,day,context_key,source_entry_id,seconds,title,detail,
  projeto_id,cliente_id,empresa_id,target_day,target_start_at,target_end_at)
 values(uid,p_request_id,p_day,p_context_key,daily.apontamento_id,p_seconds,clean_title,clean_detail,
  p_projeto_id,p_cliente_id,p_empresa_id,p_target_day,p_inicio,p_fim);
 insert into public.apontamentos(id,profile_id,cliente_id,empresa_id,projeto_id,data,hora_inicio,hora_fim,descricao,detalhe,
  horas_gastas,modo,status,approval_status,tipo)
 values(child_id,uid,destination.cliente_id,destination.empresa_id,p_projeto_id,p_target_day,p_inicio,p_fim,clean_title,clean_detail,
  p_seconds/3600,'manual','finalizado','aprovado',destination.tipo);
 update public.activity_capture_splits set child_entry_id=child_id
  where profile_id=uid and request_id=p_request_id;
 update public.activity_daily set detected_seconds=remaining_seconds,updated_at=now()
  where profile_id=uid and day=p_day and context_key=p_context_key;
 if not found then raise exception 'A atividade pendente não foi atualizada'; end if;
 return jsonb_build_object('request_id',p_request_id,'child_entry_id',child_id,
  'split_seconds',p_seconds,'remaining_seconds',remaining_seconds);
end $function$;
revoke all on function private.split_pending_daily_activity(date,date,text,uuid,text,text,numeric,timestamptz,timestamptz,uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function private.split_pending_daily_activity(date,date,text,uuid,text,text,numeric,timestamptz,timestamptz,uuid,uuid,uuid) to authenticated;
create function public.split_pending_daily_activity(
 p_day date,p_target_day date,p_context_key text,p_request_id uuid,p_title text,p_detail text,p_seconds numeric,
 p_inicio timestamptz,p_fim timestamptz,p_projeto_id uuid,p_cliente_id uuid,p_empresa_id uuid)
returns jsonb language sql security invoker set search_path='' as $function$
 select private.split_pending_daily_activity(p_day,p_target_day,p_context_key,p_request_id,p_title,p_detail,p_seconds,
  p_inicio,p_fim,p_projeto_id,p_cliente_id,p_empresa_id)
$function$;
revoke all on function public.split_pending_daily_activity(date,date,text,uuid,text,text,numeric,timestamptz,timestamptz,uuid,uuid,uuid) from public,anon;
grant execute on function public.split_pending_daily_activity(date,date,text,uuid,text,text,numeric,timestamptz,timestamptz,uuid,uuid,uuid) to authenticated;

commit;
