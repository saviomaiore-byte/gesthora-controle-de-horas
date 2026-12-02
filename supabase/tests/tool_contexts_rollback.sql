begin;
do $$
declare u uuid:=gen_random_uuid(); other_u uuid:=gen_random_uuid(); dev uuid:=gen_random_uuid();
 day_ date:=(now() at time zone 'America/Sao_Paulo')::date; minute_ timestamptz:=date_trunc('minute',now());
 rows_ jsonb; entry_ uuid; blocked boolean:=false;
begin
 insert into auth.users(id,raw_user_meta_data) values(u,'{"nome":"SQL rollback fixture"}'),(other_u,'{"nome":"SQL rollback fixture"}');
 update public.profiles set active=true where id in(u,other_u);
 perform set_config('request.jwt.claim.sub',u::text,true);
 set local role authenticated;
 rows_:=jsonb_build_array(
  jsonb_build_object('minute_start',minute_,'context_key','site:supabase.com','context_label','Supabase','active_seconds',20,'project_hint','A classificar','app','Edge'),
  jsonb_build_object('minute_start',minute_,'context_key','app:chatgpt.exe','context_label','ChatGPT','active_seconds',30,'project_hint','A classificar','app','ChatGPT')
 );
 if public.ingest_activity_day(dev,day_,now(),rows_)<>2 then raise exception 'FAIL split minute'; end if;
 if (select sum(detected_seconds) from public.activity_daily where profile_id=u and day=day_)<>50 then raise exception 'FAIL split sum'; end if;
 entry_:=public.confirm_daily_activity(day_,'site:supabase.com','Supabase',null);
 if not exists(select 1 from public.apontamentos where id=entry_ and profile_id=u
  and projeto_id is null and cliente_id is null and tipo='interno' and descricao='Supabase'
  and approval_status='aprovado' and abs(horas_gastas-20.0/3600)<0.00000001) then raise exception 'FAIL tool-only official entry';end if;
 perform public.ingest_activity_day(dev,day_,now()+interval '1 second',rows_);
 if (select count(*) from public.activity_daily where profile_id=u and day=day_)<>2 then raise exception 'FAIL resync row count';end if;
 if not exists(select 1 from public.activity_daily where profile_id=u and day=day_
  and context_key='site:supabase.com' and confirmed_seconds=20 and apontamento_id=entry_) then raise exception 'FAIL resync preserves confirmation';end if;
 blocked:=false;
 begin perform public.ingest_activity_day(dev,day_,now()+interval '2 seconds',jsonb_set(rows_,'{1,active_seconds}','50'));
 exception when raise_exception then blocked:=true;end;
 if not blocked then raise exception 'FAIL more than 60 seconds accepted';end if;
 perform set_config('request.jwt.claim.sub',other_u::text,true);
 blocked:=false;
 begin perform public.confirm_daily_activity(day_,'app:chatgpt.exe','ChatGPT',null);
 exception when raise_exception then blocked:=true;end;
 if not blocked then raise exception 'FAIL cross-user review';end if;
 reset role;
end $$;
rollback;
