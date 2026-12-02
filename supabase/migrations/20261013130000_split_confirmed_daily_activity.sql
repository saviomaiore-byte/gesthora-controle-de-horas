begin;

create table public.activity_capture_splits (
 id uuid primary key default gen_random_uuid(),
 profile_id uuid not null references public.profiles(id) on delete cascade,
 request_id uuid not null,
 day date not null,
 context_key text not null,
 source_entry_id uuid references public.apontamentos(id) on delete set null,
 child_entry_id uuid unique references public.apontamentos(id) on delete restrict,
 seconds numeric(14,3) not null check(seconds>0 and seconds<'Infinity'::numeric),
 title text not null check(length(btrim(title)) between 1 and 160),
 detail text check(detail is null or length(detail)<=2000),
 projeto_id uuid references public.projetos(id) on delete set null,
 cliente_id uuid references public.clientes(id) on delete set null,
 empresa_id uuid references public.empresas(id) on delete set null,
 created_at timestamptz not null default now(),
 unique(profile_id,request_id),
 foreign key(profile_id,day,context_key) references public.activity_daily(profile_id,day,context_key) on delete cascade
);
create index idx_activity_capture_splits_source on public.activity_capture_splits(profile_id,day,context_key);
alter table public.activity_capture_splits enable row level security;
revoke all on public.activity_capture_splits from public,anon,authenticated;
grant select on public.activity_capture_splits to authenticated;
create policy activity_capture_splits_read_own on public.activity_capture_splits for select to authenticated
 using(profile_id=(select auth.uid()) and (select private.current_role()) is not null);

create function private.split_confirmed_daily_activity(
 p_day date,p_context_key text,p_request_id uuid,p_title text,p_detail text,p_seconds numeric,
 p_projeto_id uuid,p_cliente_id uuid,p_empresa_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $function$
declare
 uid uuid:=auth.uid(); daily public.activity_daily; original public.apontamentos;
 existing public.activity_capture_splits; destination private.activity_destination;
 child_id uuid:=gen_random_uuid(); before_seconds numeric; remaining_seconds numeric;
 remaining_confirmed numeric; clean_title text:=nullif(btrim(p_title),''); clean_detail text:=nullif(btrim(p_detail),'');
begin
 if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
 if p_day is null or nullif(btrim(p_context_key),'') is null or length(p_context_key)>180
  or p_request_id is null or clean_title is null or length(clean_title)>160
  or length(coalesce(clean_detail,''))>2000 or p_seconds is null or p_seconds<=0
  or p_seconds>='Infinity'::numeric then raise exception 'Dados da divisão inválidos'; end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
 select * into existing from public.activity_capture_splits where profile_id=uid and request_id=p_request_id for update;
 if found then
  if existing.day<>p_day or existing.context_key<>p_context_key or existing.title<>clean_title
   or existing.detail is distinct from clean_detail or existing.seconds<>p_seconds
   or existing.projeto_id is distinct from p_projeto_id or existing.cliente_id is distinct from p_cliente_id
   or existing.empresa_id is distinct from p_empresa_id then raise exception 'Identificador de divisão já usado com outros dados'; end if;
  select detected_seconds into remaining_seconds from public.activity_daily
   where profile_id=uid and day=p_day and context_key=p_context_key;
  return jsonb_build_object('request_id',existing.request_id,'child_entry_id',existing.child_entry_id,
   'split_seconds',existing.seconds,'remaining_seconds',coalesce(remaining_seconds,0));
 end if;
 select * into daily from public.activity_daily where profile_id=uid and day=p_day and context_key=p_context_key for update;
 if not found or daily.apontamento_id is null then raise exception 'Atividade confirmada não encontrada'; end if;
 if p_seconds>daily.confirmed_seconds or p_seconds>daily.detected_seconds then
  raise exception 'A divisão não pode ultrapassar o tempo confirmado disponível'; end if;
 select * into original from public.apontamentos where id=daily.apontamento_id and profile_id=uid for update;
 if not found or original.modo<>'manual' or original.status<>'finalizado'
  or original.approval_status not in ('aprovado','enviado') or original.timer_session_id is not null
  or original.capture_bucket_id is not null then raise exception 'O registro confirmado não pode ser dividido por este fluxo'; end if;
 if p_seconds>original.horas_gastas*3600+0.001 then raise exception 'A divisão excede as horas do apontamento'; end if;
 destination:=private.resolve_activity_destination(p_projeto_id,p_cliente_id,p_empresa_id);
 before_seconds:=daily.detected_seconds;
 remaining_seconds:=greatest(0,daily.detected_seconds-p_seconds);
 remaining_confirmed:=greatest(0,daily.confirmed_seconds-p_seconds);
 insert into public.activity_capture_splits(profile_id,request_id,day,context_key,source_entry_id,seconds,title,detail,
  projeto_id,cliente_id,empresa_id)
 values(uid,p_request_id,p_day,p_context_key,original.id,p_seconds,clean_title,clean_detail,
  p_projeto_id,destination.cliente_id,destination.empresa_id);
 insert into private.project_timer_write_context(transaction_id,profile_id,entry_id)
 values(txid_current(),uid,original.id) on conflict do nothing;
 if remaining_confirmed>0 then
  update public.apontamentos set horas_gastas=round(remaining_confirmed/3600,8)
   where id=original.id and profile_id=uid;
  if not found then raise exception 'O apontamento original não foi atualizado'; end if;
  update public.activity_daily set detected_seconds=remaining_seconds,confirmed_seconds=remaining_confirmed,updated_at=now()
   where profile_id=uid and day=p_day and context_key=p_context_key;
 else
  update public.activity_daily set detected_seconds=remaining_seconds,confirmed_seconds=0,
   apontamento_id=null,review_label=null,projeto_id=null,updated_at=now()
   where profile_id=uid and day=p_day and context_key=p_context_key;
  delete from public.apontamentos where id=original.id and profile_id=uid;
  if not found then raise exception 'O apontamento original não pôde ser substituído'; end if;
 end if;
 insert into public.apontamentos(id,profile_id,cliente_id,empresa_id,projeto_id,data,descricao,detalhe,
  horas_gastas,modo,status,approval_status,tipo)
 values(child_id,uid,destination.cliente_id,destination.empresa_id,p_projeto_id,p_day,clean_title,clean_detail,
  p_seconds/3600,'manual','finalizado',original.approval_status,destination.tipo);
 update public.activity_capture_splits set child_entry_id=child_id
  where profile_id=uid and request_id=p_request_id;
 delete from private.project_timer_write_context where transaction_id=txid_current() and profile_id=uid and entry_id=original.id;
 return jsonb_build_object('request_id',p_request_id,'child_entry_id',child_id,'split_seconds',p_seconds,
  'source_total_seconds',before_seconds,'remaining_seconds',remaining_seconds);
end $function$;
revoke all on function private.split_confirmed_daily_activity(date,text,uuid,text,text,numeric,uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function private.split_confirmed_daily_activity(date,text,uuid,text,text,numeric,uuid,uuid,uuid) to authenticated;
create function public.split_confirmed_daily_activity(
 p_day date,p_context_key text,p_request_id uuid,p_title text,p_detail text,p_seconds numeric,
 p_projeto_id uuid,p_cliente_id uuid,p_empresa_id uuid)
returns jsonb language sql security invoker set search_path='' as $function$
 select private.split_confirmed_daily_activity(p_day,p_context_key,p_request_id,p_title,p_detail,p_seconds,
  p_projeto_id,p_cliente_id,p_empresa_id)
$function$;
revoke all on function public.split_confirmed_daily_activity(date,text,uuid,text,text,numeric,uuid,uuid,uuid) from public,anon;
grant execute on function public.split_confirmed_daily_activity(date,text,uuid,text,text,numeric,uuid,uuid,uuid) to authenticated;

create or replace function private.ingest_activity_day_for(p_profile uuid,p_device uuid,p_day date,p_captured_at timestamptz,p_rows jsonb)
returns integer language plpgsql security definer set search_path='' as $function$
declare uid uuid:=p_profile; n integer; filtered jsonb;
begin
 n:=private.ingest_activity_day_core_for(p_profile,p_device,p_day,p_captured_at,p_rows);
 select coalesce(jsonb_agg(x),'[]'::jsonb) into filtered from jsonb_array_elements(p_rows) x
  where not private.timer_overlaps_capture_for(p_profile,(x->>'minute_start')::timestamptz,
   (x->>'minute_start')::timestamptz+interval '1 minute');
 if filtered<>p_rows then n:=private.ingest_activity_day_core_for(p_profile,p_device,p_day,p_captured_at,filtered); end if;
 update public.activity_daily d set detected_seconds=greatest(d.confirmed_seconds,d.detected_seconds-coalesce((
  select sum(s.seconds) from public.activity_capture_splits s where s.profile_id=p_profile and s.day=p_day and s.context_key=d.context_key
 ),0)),updated_at=now()
 where d.profile_id=p_profile and d.day=p_day and exists(select 1 from public.activity_capture_splits s
  where s.profile_id=p_profile and s.day=p_day and s.context_key=d.context_key);
 return n;
end $function$;
revoke all on function private.ingest_activity_day_for(uuid,uuid,date,timestamptz,jsonb) from public,anon,authenticated;
grant execute on function private.ingest_activity_day_for(uuid,uuid,date,timestamptz,jsonb) to authenticated;

commit;
