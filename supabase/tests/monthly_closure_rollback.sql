begin;
do $$
declare
 u uuid:=gen_random_uuid(); other_u uuid:=gen_random_uuid();
 month_ date:=(date_trunc('month',now() at time zone 'America/Sao_Paulo')-interval '1 month')::date;
 result_ jsonb;
begin
 insert into auth.users(id,raw_user_meta_data) values(u,'{"nome":"SQL rollback fixture"}'),(other_u,'{"nome":"SQL rollback fixture"}');
 update public.profiles set active=true where id in(u,other_u);
 insert into public.activity_daily(profile_id,day,context_key,context_label,app,project_hint,detected_seconds,confirmed_seconds,first_seen_at,last_seen_at)
 values
  (u,month_,'site:supabase.com','Supabase','Edge','A classificar',600,300,month_::timestamptz,month_::timestamptz+interval '10 minutes'),
  (u,month_+1,'app:chatgpt.exe','Projeto - GPT','ChatGPT','A classificar',900,900,(month_+1)::timestamptz,(month_+1)::timestamptz+interval '15 minutes');
 perform set_config('request.jwt.claim.sub',u::text,true);
 set local role authenticated;
 result_:=public.close_completed_activity_months();
 if result_->>'archived_months'<>'1' or result_->>'deleted_daily_rows'<>'2' then raise exception 'FAIL closure result %',result_;end if;
 if exists(select 1 from public.activity_daily where profile_id=u and day>=month_ and day<(month_+interval '1 month')::date) then raise exception 'FAIL daily rows retained';end if;
 if not exists(select 1 from public.activity_monthly_summaries where profile_id=u and month_start=month_
  and detected_seconds=1500 and confirmed_seconds=1200 and context_count=2 and top_context_label='Projeto - GPT' and top_context_seconds=900) then raise exception 'FAIL summary';end if;
 if (select sum(detected_seconds) from public.activity_monthly_contexts where profile_id=u and month_start=month_)<>1500 then raise exception 'FAIL contexts total';end if;
 result_:=public.close_completed_activity_months();
 if result_->>'archived_months'<>'0' or result_->>'deleted_daily_rows'<>'0' then raise exception 'FAIL idempotency %',result_;end if;
 perform set_config('request.jwt.claim.sub',other_u::text,true);
 if exists(select 1 from public.activity_monthly_summaries where profile_id=u) then raise exception 'FAIL cross-user summary read';end if;
 reset role;
end $$;
rollback;
