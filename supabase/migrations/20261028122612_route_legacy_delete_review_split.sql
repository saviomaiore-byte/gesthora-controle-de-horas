begin;

-- Uma interface já aberta ainda chama delete_apontamento_oficial para o filho
-- da divisão V1. Encaminhar esse caso para a devolução evita o erro de FK e
-- preserva o comportamento desejado mesmo antes de atualizar o frontend.
create or replace function private.delete_apontamento_oficial(p_apontamento_id uuid)
 returns void
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare uid uuid:=auth.uid(); entry public.apontamentos; activity public.activity_daily;
begin
 if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
 select * into entry from public.apontamentos
  where id=p_apontamento_id and profile_id=uid and status='finalizado' and approval_status='aprovado'
   and (modo='manual' or (modo='ponto' and timer_session_id is null))
  for update;
 if not found then raise exception 'Apontamento não encontrado'; end if;
 if exists(select 1 from public.activity_capture_splits s
  where s.profile_id=uid and s.child_entry_id=entry.id) then
  perform private.devolver_registro_para_revisao(entry.id);
  return;
 end if;
 select * into activity from public.activity_daily where apontamento_id=p_apontamento_id and profile_id=uid for update;
 if found then
  update public.activity_daily set confirmed_seconds=0,apontamento_id=null,projeto_id=null,review_label=null,updated_at=now()
   where profile_id=uid and day=activity.day and context_key=activity.context_key;
 end if;
 delete from public.apontamentos where id=p_apontamento_id and profile_id=uid;
end $function$;

notify pgrst,'reload schema';
commit;
