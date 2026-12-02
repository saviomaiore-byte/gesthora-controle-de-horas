begin;

-- Fixed retention boundary requested after the history reset; never use now().
create function private.capture_history_start() returns timestamptz
language sql immutable set search_path='' as $$
 select timestamptz '2026-10-21 00:00:00 America/Sao_Paulo'
$$;
revoke all on function private.capture_history_start() from public,anon,authenticated;

create function private.filter_capture_history(p_segments jsonb) returns jsonb
language plpgsql immutable set search_path='' as $$
declare item jsonb; result jsonb:='[]'; start_ timestamptz; end_ timestamptz;
 cutoff timestamptz:=private.capture_history_start(); intervals jsonb; seconds_ numeric;
begin
 if p_segments is null or jsonb_typeof(p_segments)<>'array'
  or jsonb_array_length(p_segments)>5000 or pg_column_size(p_segments)>5242880 then return p_segments; end if;
 for item in select value from jsonb_array_elements(p_segments) loop
  start_:=(item->>'start_at')::timestamptz;
  end_:=(item->>'end_at')::timestamptz;
  -- Malformed intervals remain subject to the ingester's usual validation.
  if start_ is null or end_ is null or not isfinite(start_) or not isfinite(end_) or end_<=start_ then
   result:=result||jsonb_build_array(item); continue;
  end if;
  if end_<=cutoff then continue; end if;
  if start_<cutoff then
   if end_-start_>interval '24 hours' or (item->>'active_seconds') is null
     or (item->>'active_seconds')::numeric<0
     or (item->>'active_seconds')::numeric>extract(epoch from(end_-start_)) then
    raise exception 'Segmento inválido'; end if;
   if item->'active_intervals' is null or item->'active_intervals'='null'::jsonb then
    if (item->>'active_seconds')::numeric=0 then intervals:='[]';
    elsif (item->>'active_seconds')::numeric=extract(epoch from(end_-start_)) then
     intervals:=jsonb_build_array(jsonb_build_object('start_at',cutoff,'end_at',end_));
    else raise exception 'Atividade parcial exige intervalos ativos exatos'; end if;
   else
    if jsonb_typeof(item->'active_intervals')<>'array' or jsonb_array_length(item->'active_intervals')>100 then
     raise exception 'Intervalos ativos inválidos'; end if;
    if exists(select 1 from jsonb_to_recordset(item->'active_intervals') x(start_at timestamptz,end_at timestamptz)
      where start_at is null or end_at is null or not isfinite(start_at) or not isfinite(end_at)
       or start_at<start_ or end_at>end_ or end_at<=start_at) then
     raise exception 'Intervalo ativo fora do segmento'; end if;
    if abs((select coalesce(sum(extract(epoch from(x.end_at-x.start_at))),0)
      from jsonb_to_recordset(item->'active_intervals') x(start_at timestamptz,end_at timestamptz))
      -(item->>'active_seconds')::numeric)>0.000001 then raise exception 'Duração divergente'; end if;
    if exists(select 1 from jsonb_array_elements(item->'active_intervals') with ordinality a(v,i)
      join jsonb_array_elements(item->'active_intervals') with ordinality b(v,i) on a.i<b.i
      where tstzrange((a.v->>'start_at')::timestamptz,(a.v->>'end_at')::timestamptz,'[)')
       && tstzrange((b.v->>'start_at')::timestamptz,(b.v->>'end_at')::timestamptz,'[)')) then
     raise exception 'Intervalos ativos sobrepostos'; end if;
    select coalesce(jsonb_agg(jsonb_build_object('start_at',greatest(x.start_at,cutoff),'end_at',x.end_at)),'[]')
     into intervals from jsonb_to_recordset(item->'active_intervals') x(start_at timestamptz,end_at timestamptz)
     where x.end_at>cutoff;
   end if;
   select coalesce(sum(extract(epoch from(x.end_at-x.start_at))),0) into seconds_
    from jsonb_to_recordset(intervals) x(start_at timestamptz,end_at timestamptz);
   item:=item||jsonb_build_object('start_at',cutoff,'active_intervals',intervals,'active_seconds',seconds_);
  end if;
  result:=result||jsonb_build_array(item);
 end loop;
 return result;
end $$;
revoke all on function private.filter_capture_history(jsonb) from public,anon,authenticated;

-- Patch the current definitions, preserving later fixes and existing ACLs.
do $patch$
declare signature text; definition text; anchor text; replacement text;
begin
 foreach signature in array array[
  'private.ingest_activity_day_core_for(uuid,uuid,date,timestamptz,jsonb)',
  'private.ingest_activity_day_before_timers(uuid,date,timestamptz,jsonb)',
  'private.ingest_activity_daily_urls(uuid,date,timestamptz,jsonb)'
 ] loop
  definition:=replace(pg_get_functiondef(signature::regprocedure),chr(13),'');
  anchor:=case when signature like '%daily_urls%' then ' if not exists(select 1 from public.capture_devices'
    else ' if p_day>(now()' end;
  replacement:=$insert$ if p_day < (private.capture_history_start() at time zone 'America/Sao_Paulo')::date then
  if not exists(select 1 from public.capture_devices where profile_id=uid and device_id=p_device) then
   raise exception 'Computador não vinculado'; end if;
  return 0;
 end if;
$insert$||anchor;
  if position(anchor in definition)=0 then raise exception 'Unexpected definition: %',signature; end if;
  execute replace(definition,anchor,replacement);
 end loop;
 foreach signature in array array[
  'private.ingest_activity_segments_for(uuid,uuid,timestamptz,jsonb)',
  'private.ingest_activity_segments_v2(uuid,timestamptz,jsonb)'
 ] loop
  definition:=replace(pg_get_functiondef(signature::regprocedure),chr(13),'');
  anchor:=' perform pg_advisory_xact_lock(hashtextextended(uid::text,0));';
  if position(anchor in definition)=0 then raise exception 'Unexpected definition: %',signature; end if;
  execute replace(definition,anchor,' p_segments:=private.filter_capture_history(p_segments);'||chr(10)||anchor);
 end loop;
 signature:='public.ingest_device_activity_segments_v2(uuid,text,timestamptz,jsonb)';
 definition:=replace(pg_get_functiondef(signature::regprocedure),chr(13),'');
 anchor:='private.normalize_device_capture_scopes(i.profile_id,p_segments)';
 if position(anchor in definition)=0 then raise exception 'Unexpected definition: %',signature; end if;
 execute replace(definition,anchor,'private.normalize_device_capture_scopes(i.profile_id,private.filter_capture_history(p_segments))');
end $patch$;

commit;
