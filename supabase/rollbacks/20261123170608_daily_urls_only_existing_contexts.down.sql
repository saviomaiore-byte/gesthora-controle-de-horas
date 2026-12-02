-- Reversão de 20261123170608_daily_urls_only_existing_contexts: remove o
-- filtro de contexto existente. ATENÇÃO: volta o erro 23503 para lotes com
-- URLs de buscadores/login. Não fica em supabase/migrations de propósito.
begin;
do $mig$
declare def text; filtro text := E' where exists(select 1 from public.activity_daily d where d.profile_id=uid and d.day=p_day\n   and d.context_key=private.timer_capture_context_key(x.context_key,x.context_label))\n'; n int;
begin
 def := pg_get_functiondef('private.ingest_activity_daily_urls_for(uuid,uuid,date,timestamptz,jsonb)'::regprocedure);
 n := (length(def) - length(replace(def, filtro, ''))) / length(filtro);
 if n <> 1 then raise exception 'esperava 1 ocorrência do filtro, achei %', n; end if;
 execute replace(def, filtro, '');
end $mig$;
commit;
