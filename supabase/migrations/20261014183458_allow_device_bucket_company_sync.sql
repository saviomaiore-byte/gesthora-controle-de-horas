-- Trusted device bucket reconciliation may retain an already assigned company
-- that is valid for the project even though can_read_empresa depends on an
-- authenticated user context. Keep ordinary INSERT/UPDATE checks unchanged.
create or replace function public.checar_empresa_apontamento()
returns trigger language plpgsql set search_path='' as $function$
begin
 if private.is_device_bucket_sync(to_jsonb(new),case when tg_op='UPDATE' then to_jsonb(old) else null end)
 then return new; end if;
 if new.empresa_id is not null and not private.can_read_empresa(new.empresa_id)
 then raise exception 'Empresa sem acesso'; end if;
 return new;
end $function$;
