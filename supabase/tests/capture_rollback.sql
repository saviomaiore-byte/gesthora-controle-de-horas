begin;
do $$
declare a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); dev uuid:=gen_random_uuid();
 day_ date:=(now() at time zone 'America/Sao_Paulo')::date-1;
 moment timestamptz; rows_ jsonb; n integer; blocked boolean;
begin
 moment:=day_::timestamp at time zone 'America/Sao_Paulo';
 rows_:=jsonb_build_array(jsonb_build_object(
  'minute_start',moment,'active_seconds',30,'context_key','project:pactum',
  'context_label','Pactum Logista Hub','project_hint','Pactum Logista Hub','app','Edge'));
 insert into auth.users(id,raw_user_meta_data) values(a,'{"nome":"SQL rollback fixture"}'),(b,'{"nome":"SQL rollback fixture"}');
 update public.profiles set active=true where id in(a,b);
 perform set_config('request.jwt.claim.sub',a::text,true);
 set local role authenticated;
 n:=public.ingest_activity_day(dev,day_,now(),rows_);
 if n<>1 then raise exception 'FAIL ingest'; end if;
 if not exists(select 1 from public.activity_minute_segments where profile_id=a and context_key='project:pactum'
   and raw_start_at=moment and raw_end_at=moment+interval '1 minute' and accounted_seconds=30) then
  raise exception 'FAIL minute segment not recorded'; end if;
 perform public.ingest_activity_day(dev,day_,now()+interval '1 second',rows_);
 if (select count(*) from public.activity_daily where profile_id=a and day=day_)<>1 then raise exception 'FAIL duplicate'; end if;
 if not exists(select 1 from public.activity_daily where profile_id=a and context_key='project:pactum' and detected_seconds=30) then raise exception 'FAIL daily total'; end if;
 if (select count(*) from public.activity_minute_segments where profile_id=a and context_key='project:pactum')<>1 then
  raise exception 'FAIL minute segment duplicated on re-ingest'; end if;
 blocked:=false;
 begin perform public.ingest_activity_day(gen_random_uuid(),day_,now()+interval '2 seconds',rows_); exception when raise_exception then blocked:=true;end;
 if not blocked then raise exception 'FAIL second device';end if;
 blocked:=false;
 begin perform public.ingest_activity_day(dev,day_,now()+interval '3 seconds',jsonb_set(rows_,'{0,active_seconds}','61')); exception when raise_exception then blocked:=true;end;
 if not blocked or (select detected_seconds from public.activity_daily where profile_id=a and day=day_ and context_key='project:pactum')<>30 then raise exception 'FAIL invalid atomic rollback';end if;
 if (select count(*) from public.activity_minute_segments where profile_id=a and context_key='project:pactum')<>1 then
  raise exception 'FAIL minute segment survived a rolled-back invalid batch'; end if;
 blocked:=false;
 begin perform public.ingest_activity_day(dev,day_,now()-interval '5 minutes',rows_); exception when raise_exception then blocked:=true;end;
 if not blocked then raise exception 'FAIL stale snapshot';end if;
 perform set_config('request.jwt.claim.sub',b::text,true);
 if exists(select 1 from public.activity_daily where profile_id=a) then raise exception 'FAIL read other';end if;
 if exists(select 1 from public.activity_minute_segments where profile_id=a) then raise exception 'FAIL read other segments';end if;
 blocked:=false;
 begin delete from public.activity_daily where profile_id=a; exception when insufficient_privilege then blocked:=true;end;
 if not blocked then raise exception 'FAIL direct delete permitted';end if;
 blocked:=false;
 begin delete from public.activity_minute_segments where profile_id=a; exception when insufficient_privilege then blocked:=true;end;
 if not blocked then raise exception 'FAIL direct delete permitted on segments';end if;
 blocked:=false;
 begin insert into public.capture_devices(profile_id,device_id)values(a,dev);exception when insufficient_privilege then blocked:=true;end;
 if not blocked then raise exception 'FAIL spoof identity';end if;
 reset role;
 update public.profiles set active=false where id=a;
 perform set_config('request.jwt.claim.sub',a::text,true);
 set local role authenticated;
 if exists(select 1 from public.activity_daily where profile_id=a) then raise exception 'FAIL inactive read';end if;
 blocked:=false;
 begin perform public.ingest_activity_day(dev,day_,now()+interval '4 seconds',rows_);exception when raise_exception then blocked:=true;end;
 if not blocked then raise exception 'FAIL inactive RPC';end if;
 set local role anon;
 blocked:=false;
 begin perform * from public.activity_daily;exception when insufficient_privilege then blocked:=true;end;
 if not blocked then raise exception 'FAIL anon';end if;
 reset role;
end $$;
rollback;
