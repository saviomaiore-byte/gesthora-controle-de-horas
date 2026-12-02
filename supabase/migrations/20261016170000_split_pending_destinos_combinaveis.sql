begin;

-- "Registrar tempo" (fila de revisão) exigia escolher exatamente um entre
-- projeto/cliente/empresa (resolve_activity_destination). O Registros já deixa
-- os três campos livres e combináveis há tempos (RecordsContent.saveManual);
-- esta migração alinha a criação de registro pela fila de revisão ao mesmo
-- comportamento, sem mexer em resolve_activity_destination nem nos outros
-- chamadores dela (confirm_daily_activity, allocate_context_time,
-- upsert_context_rule, os fluxos V2) — a trava "só um" continua valendo ali.
create or replace function private.split_pending_daily_activity(
 p_day date,p_target_day date,p_context_key text,p_request_id uuid,p_title text,p_detail text,p_seconds numeric,
 p_inicio timestamptz,p_fim timestamptz,p_projeto_id uuid,p_cliente_id uuid,p_empresa_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $function$
declare
 uid uuid:=auth.uid(); daily public.activity_daily; existing public.activity_capture_splits;
 child_id uuid:=gen_random_uuid(); remaining_seconds numeric; record_tipo text;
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
 if p_projeto_id is not null and not private.can_read_project(p_projeto_id) then raise exception 'Projeto sem acesso'; end if;
 if p_cliente_id is not null and not private.can_read_client(p_cliente_id) then raise exception 'Cliente sem acesso'; end if;
 if p_empresa_id is not null and not private.can_read_empresa(p_empresa_id) then raise exception 'Empresa sem acesso'; end if;
 record_tipo:=case when p_projeto_id is not null or p_cliente_id is not null then 'projeto' else 'interno' end;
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
 remaining_seconds:=daily.detected_seconds-p_seconds;
 insert into public.activity_capture_splits(profile_id,request_id,day,context_key,source_entry_id,seconds,title,detail,
  projeto_id,cliente_id,empresa_id,target_day,target_start_at,target_end_at)
 values(uid,p_request_id,p_day,p_context_key,daily.apontamento_id,p_seconds,clean_title,clean_detail,
  p_projeto_id,p_cliente_id,p_empresa_id,p_target_day,p_inicio,p_fim);
 insert into public.apontamentos(id,profile_id,cliente_id,empresa_id,projeto_id,data,hora_inicio,hora_fim,descricao,detalhe,
  horas_gastas,modo,status,approval_status,tipo)
 values(child_id,uid,p_cliente_id,p_empresa_id,p_projeto_id,p_target_day,p_inicio,p_fim,clean_title,clean_detail,
  p_seconds/3600,'manual','finalizado','aprovado',record_tipo);
 update public.activity_capture_splits set child_entry_id=child_id
  where profile_id=uid and request_id=p_request_id;
 update public.activity_daily set detected_seconds=remaining_seconds,updated_at=now()
  where profile_id=uid and day=p_day and context_key=p_context_key;
 if not found then raise exception 'A atividade pendente não foi atualizada'; end if;
 return jsonb_build_object('request_id',p_request_id,'child_entry_id',child_id,
  'split_seconds',p_seconds,'remaining_seconds',remaining_seconds);
end $function$;

notify pgrst,'reload schema';
commit;
