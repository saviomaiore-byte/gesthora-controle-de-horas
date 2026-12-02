begin;

-- A coleta substitui activity_daily a cada envio. Apagar uma linha já
-- dividida remove activity_capture_splits por ON DELETE CASCADE, embora o
-- apontamento criado permaneça; o tempo então reaparece como pendente.
-- Preservar essa linha permite ao upsert atualizar a captura e à rotina
-- ingest_activity_day_for descontar novamente os segundos já registrados.
do $migration$
declare
 definition text;
 old_clause constant text := 'where d.profile_id=uid and d.day=p_day and d.confirmed_seconds=0 and d.apontamento_id is null;';
 new_clause constant text := 'where d.profile_id=uid and d.day=p_day and d.confirmed_seconds=0 and d.apontamento_id is null
  and not exists (
   select 1 from public.activity_capture_splits s
   where s.profile_id=d.profile_id and s.day=d.day and s.context_key=d.context_key
  );';
begin
 select pg_get_functiondef(p.oid) into definition
 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
 where n.nspname='private' and p.proname='ingest_activity_day_core_for'
  and pg_get_function_identity_arguments(p.oid)='p_profile uuid, p_device uuid, p_day date, p_captured_at timestamp with time zone, p_rows jsonb';
 if definition is null or position(old_clause in definition)=0 then
  raise exception 'Definição inesperada de ingest_activity_day_core_for';
 end if;
 execute replace(definition,old_clause,new_clause);
end
$migration$;

notify pgrst,'reload schema';
commit;
