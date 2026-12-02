-- Rascunho automático de título e descrição por contexto e dia, gerado no
-- agente. Visível só ao dono; escrito só pelo dispositivo autenticado.
-- Sem FK para activity_daily: a ingestão apaga e recria essas linhas.
create table public.activity_description_drafts(
 profile_id uuid not null references public.profiles(id) on delete cascade,
 day date not null,
 context_key text not null check(length(context_key) between 1 and 180),
 title text not null default '' check(length(title)<=160),
 detail text not null default '' check(length(detail)<=2000),
 covered_from timestamptz,
 covered_until timestamptz not null,
 active_seconds numeric not null check(active_seconds>=0 and active_seconds<=86400),
 generated_at timestamptz not null,
 primary key(profile_id,day,context_key)
);
alter table public.activity_description_drafts enable row level security;
revoke all on public.activity_description_drafts from public,anon,authenticated;
grant select on public.activity_description_drafts to authenticated;
create policy activity_description_drafts_own_read on public.activity_description_drafts
 for select to authenticated
 using (profile_id=(select auth.uid()) and (select private.current_role()) is not null);

create function public.ingest_device_activity_descriptions(
 p_credential uuid,p_secret text,p_day date,p_generated_at timestamptz,p_rows jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $function$
declare i record; n integer:=0; hoje date:=(now() at time zone 'America/Sao_Paulo')::date;
begin
 select * into i from private.require_capture_device(p_credential,p_secret);
 if i.state<>'active' then return jsonb_build_object('ok',false,'state',i.state); end if;
 if p_day is null or p_day>hoje or p_day<hoje-7 then raise exception 'Data fora dos últimos 7 dias'; end if;
 if p_generated_at is null or p_generated_at>now()+interval '5 minutes'
  or p_rows is null or jsonb_typeof(p_rows)<>'array' or jsonb_array_length(p_rows)>200
  or pg_column_size(p_rows)>1048576 then raise exception 'Lote de descrições inválido'; end if;
 if exists(select 1 from jsonb_to_recordset(p_rows) x(context_key text,title text,detail text,
   covered_until timestamptz,active_seconds numeric)
  where nullif(btrim(context_key),'') is null or length(context_key)>180 or title is null or length(title)>160
   or detail is null or length(detail)>2000 or covered_until is null
   or active_seconds is null or not (active_seconds between 0 and 86400)) then
  raise exception 'Descrição inválida'; end if;

 delete from public.activity_description_drafts d where d.profile_id=i.profile_id and d.day<hoje-30;

 with linhas as (
  select distinct on (y.chave) y.* from (
   select private.timer_capture_context_key(x.context_key,x.title) as chave,x.title,x.detail,x.covered_from,
    x.covered_until,x.active_seconds
   from jsonb_to_recordset(p_rows) x(context_key text,title text,detail text,covered_from timestamptz,
    covered_until timestamptz,active_seconds numeric)) y
  order by y.chave,y.active_seconds desc)
 insert into public.activity_description_drafts as d(profile_id,day,context_key,title,detail,covered_from,
  covered_until,active_seconds,generated_at)
 select i.profile_id,p_day,l.chave,l.title,l.detail,l.covered_from,l.covered_until,l.active_seconds,p_generated_at
 from linhas l
 where not exists(select 1 from public.activity_capture_splits s
  where s.profile_id=i.profile_id and s.day=p_day and s.context_key=l.chave
   and (l.covered_from is null or s.created_at>l.covered_from))
 on conflict(profile_id,day,context_key) do update set title=excluded.title,detail=excluded.detail,
  covered_from=excluded.covered_from,covered_until=excluded.covered_until,
  active_seconds=excluded.active_seconds,generated_at=excluded.generated_at
  where d.generated_at<excluded.generated_at;
 get diagnostics n=row_count;

 return jsonb_build_object('ok',true,'result',jsonb_build_object('saved',n,'registered_until',coalesce((
  select jsonb_object_agg(q.context_key,q.ate) from (
   select s.context_key,max(s.created_at) as ate from public.activity_capture_splits s
   where s.profile_id=i.profile_id and s.day=p_day group by s.context_key) q),'{}'::jsonb)));
end $function$;

create function public.my_activity_descriptions(p_day date)
returns table(context_key text,title text,detail text,covered_until timestamptz,generated_at timestamptz)
language sql stable security definer set search_path to '' as $function$
 select d.context_key,d.title,d.detail,d.covered_until,d.generated_at
 from public.activity_description_drafts d
 where d.profile_id=auth.uid() and private.current_role() is not null and d.day=p_day
  and not exists(select 1 from public.activity_capture_splits s
   where s.profile_id=d.profile_id and s.day=d.day and s.context_key=d.context_key
    and (d.covered_from is null or s.created_at>d.covered_from))
$function$;

revoke all on function public.ingest_device_activity_descriptions(uuid,text,date,timestamptz,jsonb) from public;
grant execute on function public.ingest_device_activity_descriptions(uuid,text,date,timestamptz,jsonb) to anon,authenticated;
revoke all on function public.my_activity_descriptions(date) from public,anon;
grant execute on function public.my_activity_descriptions(date) to authenticated;
notify pgrst,'reload schema';
