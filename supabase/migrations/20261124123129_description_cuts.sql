-- Correções da revisão independente (24/11/2026), antes do lançamento:
-- 1. o corte do rascunho só existe quando o registro esgota o tempo pendente
--    (dividir parte não apaga a descrição do restante);
-- 2. o corte é o fim coberto pelo rascunho confirmado, no relógio do PC, e não
--    a hora do clique: o intervalo entre os dois não some;
-- 3. devolver um registro não expõe um rascunho que só cobre o fim do dia;
-- 4. a limpeza de 30 dias não depende do agente da própria pessoa.
create table private.activity_description_cuts(
 split_id uuid primary key references public.activity_capture_splits(id) on delete cascade,
 profile_id uuid not null,
 day date not null,
 context_key text not null,
 cut_at timestamptz not null
);
create index activity_description_cuts_context_idx on private.activity_description_cuts(profile_id,day,context_key);
alter table private.activity_description_cuts enable row level security;
revoke all on private.activity_description_cuts from public,anon,authenticated;
create index activity_description_drafts_day_idx on public.activity_description_drafts(day);

create function private.description_cut(p_profile uuid,p_day date,p_key text)
returns timestamptz language sql stable security definer set search_path to '' as $function$
 select max(c.cut_at) from private.activity_description_cuts c
 where c.profile_id=p_profile and c.day=p_day and c.context_key=p_key
$function$;
revoke all on function private.description_cut(uuid,date,text) from public,anon,authenticated;

-- A divisão é inserida antes de o tempo ser descontado de activity_daily.
create function private.record_description_cut()
returns trigger language plpgsql security definer set search_path to '' as $function$
declare pendente numeric; corte timestamptz;
begin
 begin
  select d.detected_seconds-d.confirmed_seconds into pendente from public.activity_daily d
   where d.profile_id=new.profile_id and d.day=new.day and d.context_key=new.context_key;
  if pendente is null or new.seconds<pendente-1 then return null; end if;
  select r.covered_until into corte from public.activity_description_drafts r
   where r.profile_id=new.profile_id and r.day=new.day and r.context_key=new.context_key
    and r.covered_from is not distinct from private.description_cut(new.profile_id,new.day,new.context_key);
  insert into private.activity_description_cuts(split_id,profile_id,day,context_key,cut_at)
  values(new.id,new.profile_id,new.day,new.context_key,least(coalesce(corte,new.created_at),now()))
  on conflict(split_id) do nothing;
 exception when others then
  raise warning 'corte da descrição não registrado: %',sqlstate; -- nunca impede o registro de horas
 end;
 return null;
end $function$;
revoke all on function private.record_description_cut() from public,anon,authenticated;
create trigger trg_record_description_cut after insert on public.activity_capture_splits
 for each row execute function private.record_description_cut();

-- Registros de hoje e ontem feitos antes desta migração.
insert into private.activity_description_cuts(split_id,profile_id,day,context_key,cut_at)
select s.id,s.profile_id,s.day,s.context_key,s.created_at from public.activity_capture_splits s
where s.day>=(now() at time zone 'America/Sao_Paulo')::date-1
on conflict(split_id) do nothing;

drop policy activity_description_drafts_own_read on public.activity_description_drafts;
create policy activity_description_drafts_own_read on public.activity_description_drafts
 for select to authenticated
 using (profile_id=(select auth.uid()) and (select private.current_role()) is not null
  and day>=(now() at time zone 'America/Sao_Paulo')::date-30);

create or replace function public.ingest_device_activity_descriptions(
 p_credential uuid,p_secret text,p_day date,p_generated_at timestamptz,p_rows jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $function$
declare i record; n integer:=0; hoje date:=(now() at time zone 'America/Sao_Paulo')::date; gerado timestamptz;
begin
 select * into i from private.require_capture_device(p_credential,p_secret);
 if i.state<>'active' then return jsonb_build_object('ok',false,'state',i.state); end if;
 if p_day is null or p_day>hoje or p_day<hoje-7 then raise exception 'Data fora dos últimos 7 dias'; end if;
 if p_generated_at is null or not isfinite(p_generated_at)
  or p_rows is null or jsonb_typeof(p_rows)<>'array' or jsonb_array_length(p_rows)>200
  or pg_column_size(p_rows)>1048576 then raise exception 'Lote de descrições inválido'; end if;
 -- Relógio do PC adiantado não pode bloquear nem travar envios futuros.
 gerado:=least(p_generated_at,clock_timestamp());
 if exists(select 1 from jsonb_to_recordset(p_rows) x(context_key text,title text,detail text,
   covered_until timestamptz,active_seconds numeric)
  where nullif(btrim(context_key),'') is null or length(context_key)>180 or title is null or length(title)>160
   or detail is null or length(detail)>2000 or covered_until is null or not isfinite(covered_until)
   or active_seconds is null or not (active_seconds between 0 and 86400)) then
  raise exception 'Descrição inválida'; end if;

 -- De todos: quem desinstalou o agente também precisa ser limpo.
 delete from public.activity_description_drafts d where d.day<hoje-30;

 with linhas as (
  select distinct on (y.chave) y.* from (
   select private.timer_capture_context_key(x.context_key,x.title) as chave,x.title,x.detail,x.covered_from,
    x.covered_until,x.active_seconds
   from jsonb_to_recordset(p_rows) x(context_key text,title text,detail text,covered_from timestamptz,
    covered_until timestamptz,active_seconds numeric)) y
  order by y.chave,y.active_seconds desc)
 insert into public.activity_description_drafts as d(profile_id,day,context_key,title,detail,covered_from,
  covered_until,active_seconds,generated_at)
 select i.profile_id,p_day,l.chave,l.title,l.detail,l.covered_from,l.covered_until,l.active_seconds,gerado
 from linhas l
 where l.covered_from is not distinct from private.description_cut(i.profile_id,p_day,l.chave)
 on conflict(profile_id,day,context_key) do update set title=excluded.title,detail=excluded.detail,
  covered_from=excluded.covered_from,covered_until=excluded.covered_until,
  active_seconds=excluded.active_seconds,generated_at=excluded.generated_at
  where d.generated_at<excluded.generated_at;
 get diagnostics n=row_count;

 return jsonb_build_object('ok',true,'result',jsonb_build_object('saved',n,'registered_until',coalesce((
  select jsonb_object_agg(q.context_key,q.ate) from (
   select c.context_key,max(c.cut_at) as ate from private.activity_description_cuts c
   where c.profile_id=i.profile_id and c.day=p_day group by c.context_key) q),'{}'::jsonb)));
end $function$;

create or replace function public.my_activity_descriptions(p_day date)
returns table(context_key text,title text,detail text,covered_until timestamptz,generated_at timestamptz)
language sql stable security definer set search_path to '' as $function$
 select d.context_key,d.title,d.detail,d.covered_until,d.generated_at
 from public.activity_description_drafts d
 where d.profile_id=auth.uid() and private.current_role() is not null and d.day=p_day
  and d.day>=(now() at time zone 'America/Sao_Paulo')::date-30
  and d.covered_from is not distinct from private.description_cut(d.profile_id,d.day,d.context_key)
$function$;
notify pgrst,'reload schema';
