begin;

-- A lixeira de Registros já devolve buckets V2. Registros criados pela revisão
-- V1 usam activity_capture_splits e também precisam voltar à fila: remover o
-- vínculo antes do apontamento e devolver os segundos ao saldo do contexto.
do $migration$
declare
 definition text;
 old_declaration constant text := 'uid uuid:=auth.uid(); e public.apontamentos; b public.project_activity_buckets; n integer;';
 new_declaration constant text := 'uid uuid:=auth.uid(); e public.apontamentos; b public.project_activity_buckets; v_split public.activity_capture_splits; n integer;';
 old_branch constant text := $old$if e.capture_bucket_id is null then
  raise exception 'Este registro não veio da captura automática'; end if;$old$;
 new_branch constant text := $new$if e.capture_bucket_id is null then
  select * into v_split from public.activity_capture_splits
   where profile_id=uid and child_entry_id=e.id for update;
  if not found then raise exception 'Este registro não veio da captura automática'; end if;
  if e.timer_session_id is not null or e.modo<>'manual' or e.status<>'finalizado'
   or e.approval_status<>'aprovado' then
   raise exception 'Este registro não pode voltar para a revisão';
  end if;
  perform 1 from public.activity_daily
   where profile_id=uid and day=v_split.day and context_key=v_split.context_key for update;
  if not found then raise exception 'Fonte de captura do registro não encontrada'; end if;
  delete from public.activity_capture_splits where id=v_split.id and profile_id=uid;
  delete from public.apontamentos where id=e.id and profile_id=uid;
  update public.activity_daily set detected_seconds=detected_seconds+v_split.seconds,updated_at=now()
   where profile_id=uid and day=v_split.day and context_key=v_split.context_key;
  return;
 end if;$new$;
begin
 select pg_get_functiondef(p.oid) into definition
 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
 where n.nspname='private' and p.proname='devolver_registro_para_revisao'
  and pg_get_function_identity_arguments(p.oid)='p_apontamento_id uuid';
 if definition is null or position(old_declaration in definition)=0 or position(old_branch in definition)=0 then
  raise exception 'Definição inesperada de devolver_registro_para_revisao';
 end if;
 execute replace(replace(definition,old_declaration,new_declaration),old_branch,new_branch);
end
$migration$;

notify pgrst,'reload schema';
commit;
