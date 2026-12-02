-- Apaga a divisão operando/visualizando; as horas não são afetadas.
drop function if exists public.ingest_device_activity_operation(uuid,text,date,timestamptz,jsonb);
drop table if exists public.activity_operation_daily;
notify pgrst,'reload schema';
