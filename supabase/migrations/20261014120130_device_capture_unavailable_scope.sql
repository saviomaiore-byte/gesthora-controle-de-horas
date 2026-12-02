-- A project page can briefly report a scope before its status is loaded, or
-- remain open while the project changes status. A single unavailable scope
-- must not discard the rest of a device's daily evidence. Keep its stable
-- segment ID and active intervals, but account that interval outside projects.
create function private.normalize_device_capture_scopes(p_profile uuid,p_segments jsonb)
returns jsonb language plpgsql security invoker set search_path='' as $function$
declare
 item jsonb; normalized jsonb:='[]'::jsonb;
 project_id uuid; start_at timestamptz; end_at timestamptz;
begin
 -- The ingester owns input validation; do not let this preprocessor bypass it.
 if p_segments is null or jsonb_typeof(p_segments)<>'array'
   or jsonb_array_length(p_segments)>5000 or pg_column_size(p_segments)>5242880 then
  return p_segments;
 end if;
 for item in select value from jsonb_array_elements(p_segments) loop
  if jsonb_typeof(item)='object' and item ? 'project_id' and item->>'project_id' is not null then
   begin
    project_id:=(item->>'project_id')::uuid;
    start_at:=(item->>'start_at')::timestamptz;
    end_at:=(item->>'end_at')::timestamptz;
   exception when invalid_text_representation or datetime_field_overflow then
    -- Invalid fields are rejected with the normal ingester's validation.
    normalized:=normalized||jsonb_build_array(item);
    continue;
   end;
   if not exists(select 1 from public.projetos where id=project_id and created_by=p_profile) then
    raise exception 'Projeto sem acesso';
   end if;
   if start_at is not null and end_at is not null and isfinite(start_at) and isfinite(end_at)
     and end_at>start_at
     and not private.project_interval_is_capturable(project_id,p_profile,start_at,end_at) then
    item:=item-'project_id'-'scope_session_id'-'client_id';
   end if;
  end if;
  normalized:=normalized||jsonb_build_array(item);
 end loop;
 return normalized;
end $function$;
revoke all on function private.normalize_device_capture_scopes(uuid,jsonb) from public,anon,authenticated;

-- Device credentials are authenticated before normalization. Preserve every
-- other branch of the existing wrapper and pass only the normalized payload
-- to the established idempotent ingester.
create or replace function public.ingest_device_activity_segments_v2(
 p_credential uuid,p_secret text,p_captured_at timestamptz,p_segments jsonb)
returns jsonb language plpgsql security definer set search_path='' as $function$
declare i record; result jsonb;
begin
 select * into i from private.require_capture_device(p_credential,p_secret);
 if i.state<>'active' then return jsonb_build_object('ok',false,'state',i.state);end if;
 insert into private.device_capture_write_context values(txid_current(),i.profile_id,i.device_id);
 result:=to_jsonb(private.ingest_activity_segments_for(i.profile_id,i.device_id,p_captured_at,
   private.normalize_device_capture_scopes(i.profile_id,p_segments)));
 delete from private.device_capture_write_context where transaction_id=txid_current();
 return jsonb_build_object('ok',true,'result',result);
end $function$;
