-- Pausa do agente (no servidor). A coleta continua chegando do Windows, mas o
-- tempo dentro de uma pausa não vira hora: entra no mesmo desconto que os
-- cronômetros já recebem em reconcile_activity_segments_for (registros em modo
-- 'ponto' já são subtraídos de accounted_intervals, inclusive o cronômetro
-- genérico e o que ainda está rodando). Assim quem prefere registrar pelo
-- cronômetro, ou não quer que um período conte, não gera horas em dobro.
create table public.capture_pauses (
 id uuid primary key default gen_random_uuid(),
 profile_id uuid not null references public.profiles(id) on delete cascade,
 started_at timestamptz not null default now(),
 ended_at timestamptz,
 check(ended_at is null or ended_at>started_at)
);
-- No máximo uma pausa aberta por pessoa.
create unique index capture_pauses_one_open on public.capture_pauses(profile_id) where ended_at is null;
create index idx_capture_pauses_profile_time on public.capture_pauses(profile_id,started_at);

alter table public.capture_pauses enable row level security;
revoke all on public.capture_pauses from public,anon,authenticated;
grant select on public.capture_pauses to authenticated;
create policy capture_pauses_read_own on public.capture_pauses for select to authenticated
 using(profile_id=(select auth.uid()) and (select private.current_role()) is not null);

-- Horários sempre do servidor: a pausa não pode ser retroativa nem futura,
-- senão viraria uma forma de apagar tempo já capturado.
create function public.pausar_agente() returns public.capture_pauses
language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); p public.capture_pauses;
begin
 if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
 select * into p from public.capture_pauses where profile_id=uid and ended_at is null;
 if found then return p; end if;
 insert into public.capture_pauses(profile_id,started_at) values(uid,clock_timestamp()) returning * into p;
 return p;
end $$;
revoke all on function public.pausar_agente() from public,anon;
grant execute on function public.pausar_agente() to authenticated;

create function public.retomar_agente() returns public.capture_pauses
language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); p public.capture_pauses;
begin
 if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
 update public.capture_pauses set ended_at=greatest(clock_timestamp(),started_at+interval '1 millisecond')
  where profile_id=uid and ended_at is null returning * into p;
 return p;
end $$;
revoke all on function public.retomar_agente() from public,anon;
grant execute on function public.retomar_agente() to authenticated;

-- Soma as pausas ao multirange de cronômetros, na função vigente (que outras
-- migrações recentes redefinem). Falha fechada se o trecho esperado não estiver
-- lá exatamente uma vez — não reconstrói a função a partir de uma versão antiga.
do $migration$
declare
 definition text;
 needle text:=$needle$ update public.activity_capture_segments s set
  accounted_intervals=s.raw_active_intervals-timers,$needle$;
 injected text:=$inj$ -- Pausas do agente contam como cronômetro: o tempo nelas não é contabilizado.
 timers:=timers+coalesce((select range_agg(tstzrange(cp.started_at,cp.ended_at,'[)'))
  from public.capture_pauses cp
  where cp.profile_id=p_profile
   and exists(select 1 from unnest(p_days) d where tstzrange(cp.started_at,cp.ended_at,'[)') &&
    tstzrange(d::timestamp at time zone 'America/Sao_Paulo',(d+1)::timestamp at time zone 'America/Sao_Paulo','[)'))),
  '{}'::tstzmultirange);
$inj$;
begin
 select pg_get_functiondef('private.reconcile_activity_segments_for(uuid,uuid,date[])'::regprocedure) into definition;
 if length(definition)-length(replace(definition,needle,''))<>length(needle) then
  raise exception 'Não foi possível identificar unicamente o cálculo de accounted_intervals em reconcile_activity_segments_for';
 end if;
 if position('capture_pauses' in definition)>0 then
  raise exception 'reconcile_activity_segments_for já considera pausas; migração aplicada duas vezes?';
 end if;
 execute replace(definition,needle,injected||needle);
end
$migration$;

notify pgrst,'reload schema';
