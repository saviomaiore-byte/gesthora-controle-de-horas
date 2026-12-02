begin;
create function public.get_guild_progress()
returns jsonb language sql stable security definer set search_path='' as $$
 with own_entries as (
  select data,round(horas_gastas*60)::integer as minutes
  from public.apontamentos where profile_id=auth.uid() and approval_status='aprovado'
 ), daily as (
  select day,sum(detected_seconds) detected,sum(confirmed_seconds) confirmed
  from public.activity_daily where profile_id=auth.uid() group by day
 )
 select jsonb_build_object(
  'xp',coalesce((select sum(minutes) from own_entries),0),
  'registered_days',coalesce((select count(distinct data) from own_entries),0),
  'reviewed_days',coalesce((select count(*) from daily where detected>0 and detected=confirmed),0),
  'max_focus_seconds',coalesce((select max(detected_seconds) from public.activity_daily where profile_id=auth.uid()),0)
 ) where auth.uid() is not null and private.current_role() is not null
$$;
revoke all on function public.get_guild_progress() from public,anon;
grant execute on function public.get_guild_progress() to authenticated;

create function public.get_guild_ranking()
returns table(rank_position bigint,display_name text,minutes bigint,is_current boolean)
language sql stable security definer set search_path='' as $$
 with totals as (
  select p.id,p.full_name,coalesce(round(sum(a.horas_gastas*60)),0)::bigint minutes
  from public.profiles p
  left join public.apontamentos a on a.profile_id=p.id and a.approval_status='aprovado'
   and a.data>=date_trunc('week',now() at time zone 'America/Sao_Paulo')::date
   and a.data<(date_trunc('week',now() at time zone 'America/Sao_Paulo')+interval '7 days')::date
  where p.active=true group by p.id,p.full_name
 ), ranked as (
  select dense_rank() over(order by minutes desc,id) position,id,minutes,
   split_part(full_name,' ',1)||case when split_part(full_name,' ',2)<>'' then ' '||left(split_part(full_name,' ',2),1)||'.' else '' end display_name
  from totals
 )
 select position as rank_position,display_name,minutes,id=auth.uid() from ranked
 where auth.uid() is not null and private.current_role() is not null
 order by rank_position limit 20
$$;
revoke all on function public.get_guild_ranking() from public,anon;
grant execute on function public.get_guild_ranking() to authenticated;
commit;

