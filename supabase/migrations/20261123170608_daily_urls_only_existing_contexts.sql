-- URLs de contextos que o núcleo descarta (buscadores, páginas de login,
-- processos do Windows) violavam a FK activity_daily_urls → activity_daily
-- (23503) e derrubavam o lote inteiro de URLs do dia. Passa a gravar só as
-- URLs cujo contexto existe em activity_daily naquele dia.
-- Transforma o texto vivo da função (não o arquivo do repositório).
do $mig$
declare def text; alvo text := ' group by private.timer_capture_context_key(context_key,context_label),source_url'; n int;
begin
 def := pg_get_functiondef('private.ingest_activity_daily_urls_for(uuid,uuid,date,timestamptz,jsonb)'::regprocedure);
 if def like '%from public.activity_daily d where d.profile_id=uid and d.day=p_day%' then
  raise notice 'filtro já presente; nada a fazer'; return;
 end if;
 n := (length(def) - length(replace(def, alvo, ''))) / length(alvo);
 if n <> 1 then raise exception 'esperava 1 ocorrência do group by, achei %', n; end if;
 def := replace(def, alvo,
   E' where exists(select 1 from public.activity_daily d where d.profile_id=uid and d.day=p_day\n   and d.context_key=private.timer_capture_context_key(x.context_key,x.context_label))\n' || alvo);
 execute def;
end $mig$;
