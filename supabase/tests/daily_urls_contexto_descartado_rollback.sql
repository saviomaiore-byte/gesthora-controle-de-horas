-- Regressão de 20261123170608: um lote de URLs com contexto que o núcleo
-- descarta (ex.: busca no Google) não pode derrubar as demais URLs do dia.
begin;
do $test$
declare
 u uuid := gen_random_uuid(); dev uuid := gen_random_uuid();
 dia date := (now() at time zone 'America/Sao_Paulo')::date;
 cap timestamptz := now(); n int; msg text;
begin
 insert into auth.users(id, raw_user_meta_data) values (u, '{"nome":"URLs teste"}');
 update public.profiles set active = true where id = u;
 insert into public.capture_devices(profile_id, device_id) values (u, dev);
 insert into public.capture_days(profile_id, day, captured_at) values (u, dia, cap);
 insert into public.activity_daily(profile_id, day, context_key, context_label, app, project_hint, detected_seconds, confirmed_seconds, first_seen_at, last_seen_at)
 values (u, dia, 'site:exemplo.invalid', 'Exemplo', 'Edge', 'A classificar', 60, 0, cap, cap);

 begin
  n := private.ingest_activity_daily_urls_for(u, dev, dia, cap, jsonb_build_array(
   jsonb_build_object('minute_start', cap - interval '2 minutes', 'active_seconds', 30, 'context_key', 'site:exemplo.invalid',
                      'context_label', 'Exemplo', 'source_url', 'https://exemplo.invalid/pagina'),
   jsonb_build_object('minute_start', cap - interval '1 minute', 'active_seconds', 20, 'context_key', 'site:google.com',
                      'context_label', 'Google', 'source_url', 'https://www.google.com/search')));
 exception when foreign_key_violation then
  raise exception 'FAIL URL de contexto descartado violou a FK e derrubou o lote';
 end;

 if n <> 1 then raise exception 'FAIL esperava 1 URL gravada, gravou %', n; end if;
 if not exists(select 1 from public.activity_daily_urls where profile_id = u and source_url = 'https://exemplo.invalid/pagina') then
  raise exception 'FAIL URL válida não foi gravada'; end if;
 if exists(select 1 from public.activity_daily_urls where profile_id = u and context_key = 'site:google.com') then
  raise exception 'FAIL URL de contexto descartado foi gravada'; end if;
end $test$;
rollback;
