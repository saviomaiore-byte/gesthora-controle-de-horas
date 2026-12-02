-- Reversão: apaga os rascunhos ainda não confirmados. Os registros oficiais
-- não são afetados. Não fica em supabase/migrations de propósito.
begin;
drop function if exists public.my_activity_descriptions(date);
drop function if exists public.ingest_device_activity_descriptions(uuid,text,date,timestamptz,jsonb);
drop table if exists public.activity_description_drafts;
notify pgrst,'reload schema';
commit;
