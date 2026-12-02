begin;
do $$
declare
 uid uuid:=gen_random_uuid(); request_id uuid:=gen_random_uuid(); child_id uuid; retry_id uuid;
 result jsonb; blocked boolean:=false; pending numeric;
 start_at timestamptz:=((current_date::text||' 09:00:00')::timestamp at time zone 'America/Sao_Paulo');
 end_at timestamptz:=((current_date::text||' 10:00:00')::timestamp at time zone 'America/Sao_Paulo');
begin
 insert into auth.users(id,raw_user_meta_data) values(uid,'{"nome":"SQL rollback fixture"}');
 update public.profiles set active=true where id=uid;
 insert into public.activity_daily(profile_id,day,context_key,context_label,app,project_hint,
  detected_seconds,confirmed_seconds,first_seen_at,last_seen_at)
 values(uid,current_date,'app:split-pending-test','Split pending test','Editor','',5400,0,now()-interval '90 minutes',now());
 perform set_config('request.jwt.claim.sub',uid::text,true);
 set local role authenticated;
 result:=public.split_pending_daily_activity(current_date,current_date,'app:split-pending-test',request_id,
  'Atividade separada','Descrição',3600,start_at,end_at,null,null,null);
 child_id:=(result->>'child_entry_id')::uuid;
 if child_id is null or (result->>'remaining_seconds')::numeric<>1800 then raise exception 'FAIL pending split result';end if;
 select detected_seconds-confirmed_seconds into pending from public.activity_daily
  where profile_id=uid and day=current_date and context_key='app:split-pending-test';
 if pending<>1800 then raise exception 'FAIL remaining activity must stay pending';end if;
 if not exists(select 1 from public.apontamentos where id=child_id and profile_id=uid and horas_gastas=1) then raise exception 'FAIL split official entry';end if;
 result:=public.split_pending_daily_activity(current_date,current_date,'app:split-pending-test',request_id,
  'Atividade separada','Descrição',3600,start_at,end_at,null,null,null);
 retry_id:=(result->>'child_entry_id')::uuid;
 if retry_id<>child_id then raise exception 'FAIL retry must return same entry';end if;
 if (select count(*) from public.apontamentos where id=child_id)<>1 then raise exception 'FAIL retry created duplicate';end if;
 blocked:=false;
 begin
  perform public.split_pending_daily_activity(current_date,current_date,'app:split-pending-test',gen_random_uuid(),
   'Excede saldo',null,3601,start_at,end_at,null,null,null);
 exception when raise_exception then blocked:=true; end;
 if not blocked then raise exception 'FAIL split cannot exceed pending balance';end if;
 reset role;
end $$;
rollback;
