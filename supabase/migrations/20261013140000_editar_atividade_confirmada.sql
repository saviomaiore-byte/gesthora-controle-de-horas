begin;

-- Capability scoped to this transaction, account, and official entry. It lets
-- the existing approved-record trigger accept only the edit RPC below.
create table private.activity_record_write_context (
 transaction_id bigint not null,
 profile_id uuid not null,
 entry_id uuid not null references public.apontamentos(id) on delete cascade,
 primary key(transaction_id,profile_id,entry_id)
);
alter table private.activity_record_write_context enable row level security;
revoke all on private.activity_record_write_context from public,anon,authenticated;

create function private.can_edit_activity_record(p_entry_id uuid)
returns boolean language sql stable security definer set search_path='' as $$
 select exists(
  select 1 from private.activity_record_write_context c
  where c.transaction_id=txid_current() and c.profile_id=auth.uid() and c.entry_id=p_entry_id
 )
$$;
revoke all on function private.can_edit_activity_record(uuid) from public,anon;
-- Chamada de dentro de checar_acesso_apontamento, que roda com o privilégio de
-- quem faz o UPDATE (authenticated), não do dono da trigger — sem o grant, o
-- trigger quebra para QUALQUER update num apontamento aprovado, não só o do
-- próprio editar_atividade_confirmada. A função em si só retorna true se já
-- existe uma linha em activity_record_write_context pra esta transação/
-- entry_id, e só a própria RPC popula essa linha, então liberar EXECUTE pra
-- authenticated não abre nada novo.
grant execute on function private.can_edit_activity_record(uuid) to authenticated;

-- Preserve the live trigger function byte-for-byte except for one narrowly
-- scoped approved-record branch. Fail closed if the expected live branch is
-- missing or ambiguous; do not rebuild the trigger from an older migration.
do $migration$
declare
 definition text;
 needle text:=$needle$if old.approval_status='aprovado' then$needle$;
 injected text:=$branch$
  if private.can_edit_activity_record(old.id)
     and old.profile_id=auth.uid() and old.approval_status='aprovado'
     and new.approval_status=old.approval_status and new.status=old.status and new.modo=old.modo
     and new.data=old.data and new.horas_gastas=old.horas_gastas
     and new.hora_inicio is not distinct from old.hora_inicio
     and new.hora_fim is not distinct from old.hora_fim
     and new.timer_session_id is not distinct from old.timer_session_id
     and new.capture_bucket_id is not distinct from old.capture_bucket_id
     and (to_jsonb(new)-array['descricao','detalhe','projeto_id','cliente_id','empresa_id','tipo','updated_at'])
         = (to_jsonb(old)-array['descricao','detalhe','projeto_id','cliente_id','empresa_id','tipo','updated_at'])
  then return new; end if;
  $branch$;
begin
 select pg_get_functiondef('public.checar_acesso_apontamento()'::regprocedure) into definition;
 if length(definition)-length(replace(definition,needle,''))<>length(needle) then
  raise exception 'Não foi possível identificar unicamente o ramo vigente de aprovação em checar_acesso_apontamento';
 end if;
 execute replace(definition,needle,injected||needle);
end
$migration$;

create function private.editar_atividade_confirmada(
 p_apontamento_id uuid,p_title text,p_detail text,
 p_projeto_id uuid default null,p_cliente_id uuid default null,p_empresa_id uuid default null
) returns void language plpgsql security definer set search_path='' as $$
declare
 uid uuid:=auth.uid(); entry public.apontamentos; daily public.activity_daily;
 dest private.activity_destination; clean_title text:=nullif(btrim(p_title),'');
 clean_detail text:=nullif(btrim(p_detail),'');
begin
 if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
 if p_apontamento_id is null or clean_title is null or length(clean_title)>160
   or length(coalesce(clean_detail,''))>2000 then raise exception 'Dados do registro inválidos'; end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
 select * into entry from public.apontamentos
  where id=p_apontamento_id and profile_id=uid and modo='manual'
    and status='finalizado' and approval_status='aprovado'
    and timer_session_id is null and capture_bucket_id is null
  for update;
 if not found then raise exception 'Apontamento não encontrado ou não pode ser editado'; end if;
 select * into daily from public.activity_daily
  where apontamento_id=entry.id and profile_id=uid and confirmed_seconds>0
  for update;
 if not found then raise exception 'Atividade capturada não encontrada'; end if;
 dest:=private.resolve_activity_destination(p_projeto_id,p_cliente_id,p_empresa_id);
 insert into private.activity_record_write_context(transaction_id,profile_id,entry_id)
 values(txid_current(),uid,entry.id) on conflict do nothing;
 update public.activity_daily set review_label=clean_title,projeto_id=p_projeto_id,updated_at=now()
  where profile_id=uid and day=daily.day and context_key=daily.context_key;
 update public.apontamentos set descricao=clean_title,detalhe=clean_detail,
   projeto_id=p_projeto_id,cliente_id=dest.cliente_id,empresa_id=dest.empresa_id,tipo=dest.tipo
  where id=entry.id and profile_id=uid;
 delete from private.activity_record_write_context
  where transaction_id=txid_current() and profile_id=uid and entry_id=entry.id;
end
$$;
revoke all on function private.editar_atividade_confirmada(uuid,text,text,uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function private.editar_atividade_confirmada(uuid,text,text,uuid,uuid,uuid) to authenticated;

create function public.editar_atividade_confirmada(
 p_apontamento_id uuid,p_title text,p_detail text,
 p_projeto_id uuid default null,p_cliente_id uuid default null,p_empresa_id uuid default null
) returns void language sql security invoker set search_path='' as $$
 select private.editar_atividade_confirmada(p_apontamento_id,p_title,p_detail,p_projeto_id,p_cliente_id,p_empresa_id)
$$;
revoke all on function public.editar_atividade_confirmada(uuid,text,text,uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function public.editar_atividade_confirmada(uuid,text,text,uuid,uuid,uuid) to authenticated;

notify pgrst,'reload schema';
commit;
