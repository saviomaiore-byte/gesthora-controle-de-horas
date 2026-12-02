begin;
do $$
begin
 if exists (
  with legacy as (
   select profile_id,(minute_start at time zone 'America/Sao_Paulo')::date as day,
    regexp_replace(context_key,'^(site:[a-z0-9.-]+):[0-9a-f]{16}$','\1') as context_key,
    sum(active_seconds) as seconds
   from public.activity_suggestions group by 1,2,3
  )
  select 1 from legacy l left join public.activity_daily d
   on d.profile_id=l.profile_id and d.day=l.day and d.context_key=l.context_key
  where d.profile_id is null or d.detected_seconds+0.001<l.seconds
 ) then raise exception 'Resumo diário incompleto; limpeza cancelada'; end if;
end $$;
delete from public.activity_suggestions where state='sugerido' and apontamento_id is null;
commit;
