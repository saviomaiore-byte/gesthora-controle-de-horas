begin;
do $test$
declare
 a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); device uuid:=gen_random_uuid(); segment uuid:=gen_random_uuid();
 d date:=(now() at time zone 'America/Sao_Paulo')::date-1;
 cap timestamptz:=now(); minute timestamptz:=((now() at time zone 'America/Sao_Paulo')::date-1+time '10:00') at time zone 'America/Sao_Paulo';
 n integer; cred uuid:=gen_random_uuid(); secret text:='device-url-test-secret-xxxxxxxxxxxxxxxxxxxx'; result jsonb; denied boolean;
begin
 insert into auth.users(id,raw_user_meta_data) values(a,'{"nome":"URL rollback fixture"}'),(b,'{"nome":"URL rollback fixture"}');
 update public.profiles set active=true where id in(a,b);
 insert into public.capture_devices(profile_id,device_id) values(a,device);
 insert into public.capture_days(profile_id,day,captured_at) values(a,d,cap);
 insert into public.activity_daily(profile_id,day,context_key,context_label,app,project_hint,detected_seconds,first_seen_at,last_seen_at)
 values(a,d,'site:example.com','Example - Dashboard','Browser','A classificar',120,minute,minute+interval '1 minute');
 perform set_config('request.jwt.claim.sub',a::text,true);
 set local role authenticated;
 n:=public.ingest_activity_daily_urls(device,d,cap,jsonb_build_array(
  jsonb_build_object('minute_start',minute,'active_seconds',60,'context_key','site:example.com','context_label','Example - Dashboard','source_url','https://example.com/dashboard'),
  jsonb_build_object('minute_start',minute+interval '1 minute','active_seconds',60,'context_key','site:example.com','context_label','Example - Dashboard','source_url','https://example.com/projects/42')));
 if n<>2 or (select count(*) from public.activity_daily_urls where profile_id=a and day=d)<>2 then raise exception 'FAIL daily URL paths were not kept separate'; end if;
 perform public.ingest_activity_daily_urls(device,d,cap,jsonb_build_array(
  jsonb_build_object('minute_start',minute,'active_seconds',60,'context_key','site:example.com','context_label','Example - Dashboard','source_url','https://example.com/dashboard'),
  jsonb_build_object('minute_start',minute+interval '1 minute','active_seconds',60,'context_key','site:example.com','context_label','Example - Dashboard','source_url','https://example.com/projects/42')));
 if (select count(*) from public.activity_daily_urls where profile_id=a and day=d)<>2 then raise exception 'FAIL duplicate daily URL batch'; end if;
 perform set_config('request.jwt.claim.sub',b::text,true);
 if (select count(*) from public.activity_daily_urls where profile_id=a and day=d)<>0 then raise exception 'FAIL other account reads URLs'; end if;
 reset role;
 insert into public.activity_capture_segments(profile_id,device_id,segment_id,raw_start_at,raw_end_at,raw_active_seconds,
  raw_active_intervals,context_key,context_label,evidence_captured_at)
 values(a,device,segment,minute,minute+interval '1 minute',60,
  tstzmultirange(tstzrange(minute,minute+interval '1 minute','[)')),'site:example.com','Example - Dashboard',cap);
 perform set_config('request.jwt.claim.sub',a::text,true);
 set local role authenticated;
 n:=public.ingest_activity_segment_urls(device,cap,jsonb_build_array(jsonb_build_object('segment_id',segment,'source_url','https://example.com/projects/42/one')));
 if n<>1 or not exists(select 1 from public.activity_segment_urls where profile_id=a and segment_id=segment and source_url='https://example.com/projects/42/one') then raise exception 'FAIL V2 URL association'; end if;
 if not exists(select 1 from public.activity_segment_urls where profile_id=a and segment_id=segment) then raise exception 'FAIL V2 URL retry'; end if;
 reset role;

 insert into private.capture_device_credentials(id,profile_id,device_id,attempt_id,secret_hash,consent_version,activated_at)
 values(cred,a,device,gen_random_uuid(),encode(sha256(convert_to(secret,'UTF8')),'hex'),'native-v1',now());
 perform set_config('request.jwt.claim.sub','',true);
 set local role anon;
 result:=public.ingest_device_activity_segment_urls(cred,secret,cap,jsonb_build_array(jsonb_build_object('segment_id',segment,'source_url','https://example.com/device')));
 if result->>'ok'<>'true' or (result->>'result')::int<>1 then raise exception 'FAIL device V2 upload'; end if;
 result:=public.ingest_device_activity_daily_urls(cred,secret,d,cap,jsonb_build_array(jsonb_build_object('minute_start',minute,'active_seconds',60,'context_key','site:example.com','context_label','Example - Dashboard','source_url','https://example.com/device')));
 if result->>'ok'<>'true' or (result->>'result')::int<>1 then raise exception 'FAIL device V1 upload'; end if;
 result:=public.ingest_device_activity_segment_urls(cred,'wrong',cap,'[]');
 if result->>'state'<>'unauthorized' then raise exception 'FAIL wrong secret'; end if;
 denied:=false;
 begin
  perform public.ingest_device_activity_segment_urls(cred,secret,cap,jsonb_build_array(jsonb_build_object('segment_id',gen_random_uuid(),'source_url','https://example.com/foreign')));
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL foreign segment'; end if;
 reset role;
 if has_function_privilege('anon','private.ingest_activity_segment_urls_for(uuid,uuid,timestamptz,jsonb)','EXECUTE') then raise exception 'FAIL exposed private helper'; end if;
 reset role;
 if not exists(select 1 from public.activity_segment_urls where profile_id=a and segment_id=segment and source_url='https://example.com/device') then raise exception 'FAIL association'; end if;
 update private.capture_device_credentials set revoked_at=now() where id=cred;
 set local role anon;
 result:=public.ingest_device_activity_segment_urls(cred,secret,cap,'[]');
 if result->>'state'<>'revoked' then raise exception 'FAIL revoked credential'; end if;
 reset role;

end;
$test$;
rollback;
