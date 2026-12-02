begin;

create table public.activity_monthly_summaries (
 profile_id uuid not null references public.profiles(id) on delete cascade,
 month_start date not null check(month_start=date_trunc('month',month_start)::date),
 detected_seconds numeric(14,3) not null check(detected_seconds>=0),
 confirmed_seconds numeric(14,3) not null check(confirmed_seconds>=0 and confirmed_seconds<=detected_seconds),
 context_count integer not null check(context_count>=0),
 top_context_label text not null check(length(btrim(top_context_label)) between 1 and 160),
 top_context_seconds numeric(14,3) not null check(top_context_seconds>=0),
 closed_at timestamptz not null default now(),
 primary key(profile_id,month_start)
);

create table public.activity_monthly_contexts (
 profile_id uuid not null,
 month_start date not null,
 context_key text not null,
 context_label text not null check(length(btrim(context_label)) between 1 and 160),
 app text not null check(length(btrim(app)) between 1 and 80),
 detected_seconds numeric(14,3) not null check(detected_seconds>=0),
 confirmed_seconds numeric(14,3) not null check(confirmed_seconds>=0 and confirmed_seconds<=detected_seconds),
 first_seen_at timestamptz not null,
 last_seen_at timestamptz not null,
 primary key(profile_id,month_start,context_key),
 foreign key(profile_id,month_start) references public.activity_monthly_summaries(profile_id,month_start) on delete cascade
);

alter table public.activity_monthly_summaries enable row level security;
alter table public.activity_monthly_contexts enable row level security;
revoke all on public.activity_monthly_summaries,public.activity_monthly_contexts from public,anon,authenticated;
grant select on public.activity_monthly_summaries,public.activity_monthly_contexts to authenticated;
create policy monthly_summaries_read on public.activity_monthly_summaries for select to authenticated
 using((profile_id=(select auth.uid()) or (select private.current_role())='admin') and (select private.current_role()) is not null);
create policy monthly_contexts_read on public.activity_monthly_contexts for select to authenticated
 using((profile_id=(select auth.uid()) or (select private.current_role())='admin') and (select private.current_role()) is not null);

create function public.close_completed_activity_months()
returns jsonb language plpgsql security definer set search_path='' as $$
declare
 uid uuid:=auth.uid();
 cutoff date:=date_trunc('month',now() at time zone 'America/Sao_Paulo')::date;
 month_value date;
 source_detected numeric;
 source_confirmed numeric;
 archived_detected numeric;
 archived_confirmed numeric;
 top_label text;
 top_seconds numeric;
 row_n integer;
 archived_months integer:=0;
 deleted_rows integer:=0;
begin
 if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text,1));
 for month_value in
  select distinct date_trunc('month',d.day)::date
  from public.activity_daily d
  where d.profile_id=uid and d.day<cutoff
  order by 1
 loop
  if exists(select 1 from public.activity_monthly_summaries s where s.profile_id=uid and s.month_start=month_value) then
   delete from public.activity_daily d where d.profile_id=uid and d.day>=month_value and d.day<(month_value+interval '1 month')::date;
   get diagnostics row_n=row_count;
   deleted_rows:=deleted_rows+row_n;
   continue;
  end if;

  select coalesce(sum(detected_seconds),0),coalesce(sum(confirmed_seconds),0)
   into source_detected,source_confirmed
  from public.activity_daily
  where profile_id=uid and day>=month_value and day<(month_value+interval '1 month')::date;

  insert into public.activity_monthly_summaries(profile_id,month_start,detected_seconds,confirmed_seconds,context_count,top_context_label,top_context_seconds)
  values(uid,month_value,source_detected,source_confirmed,0,'Sem atividade',0);

  insert into public.activity_monthly_contexts(profile_id,month_start,context_key,context_label,app,detected_seconds,confirmed_seconds,first_seen_at,last_seen_at)
  select uid,month_value,context_key,
   (array_agg(coalesce(review_label,context_label) order by last_seen_at desc))[1],
   (array_agg(app order by last_seen_at desc))[1],
   sum(detected_seconds)::numeric(14,3),sum(confirmed_seconds)::numeric(14,3),min(first_seen_at),max(last_seen_at)
  from public.activity_daily
  where profile_id=uid and day>=month_value and day<(month_value+interval '1 month')::date
  group by context_key;

  select coalesce(sum(detected_seconds),0),coalesce(sum(confirmed_seconds),0)
   into archived_detected,archived_confirmed
  from public.activity_monthly_contexts
  where profile_id=uid and month_start=month_value;
  if archived_detected<>source_detected or archived_confirmed<>source_confirmed then
   raise exception 'Falha ao validar o resumo mensal';
  end if;

  select context_label,detected_seconds into top_label,top_seconds
  from public.activity_monthly_contexts
  where profile_id=uid and month_start=month_value
  order by detected_seconds desc,context_label limit 1;

  update public.activity_monthly_summaries set
   detected_seconds=source_detected,confirmed_seconds=source_confirmed,
   context_count=(select count(*) from public.activity_monthly_contexts where profile_id=uid and month_start=month_value),
   top_context_label=coalesce(top_label,'Sem atividade'),top_context_seconds=coalesce(top_seconds,0),closed_at=now()
  where profile_id=uid and month_start=month_value;

  delete from public.activity_daily d where d.profile_id=uid and d.day>=month_value and d.day<(month_value+interval '1 month')::date;
  get diagnostics row_n=row_count;
  deleted_rows:=deleted_rows+row_n;
  archived_months:=archived_months+1;
 end loop;

 delete from public.capture_days c where c.profile_id=uid and c.day<cutoff;
 return jsonb_build_object('archived_months',archived_months,'deleted_daily_rows',deleted_rows);
end $$;
revoke all on function public.close_completed_activity_months() from public,anon;
grant execute on function public.close_completed_activity_months() to authenticated;

commit;
