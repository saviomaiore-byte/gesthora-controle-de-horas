begin;

alter table public.apontamentos
  add column if not exists source_gap_id text;

create unique index if not exists apontamentos_profile_source_gap_uidx
  on public.apontamentos (profile_id, source_gap_id)
  where source_gap_id is not null;

create or replace function public.create_gap_activity(
  p_day date, p_minutes integer, p_projeto_id uuid,
  p_atividade text, p_gap_id text
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  existing uuid;
  entry uuid;
begin
  if uid is null or private.current_role() is null then
    raise exception 'Acesso inativo';
  end if;
  if p_gap_id is null or p_gap_id !~ '^[a-f0-9]{64}$' then
    raise exception 'Identificador da lacuna inválido';
  end if;
  select id into existing from public.apontamentos
  where profile_id = uid and source_gap_id = p_gap_id;
  if existing is not null then
    return existing;
  end if;
  entry := public.create_manual_activity(
    p_day, p_minutes, p_projeto_id, p_atividade
  );
  update public.apontamentos
  set source_gap_id = p_gap_id
  where id = entry and profile_id = uid;
  return entry;
exception when unique_violation then
  select id into existing from public.apontamentos
  where profile_id = uid and source_gap_id = p_gap_id;
  if existing is null then
    raise;
  end if;
  return existing;
end;
$$;

revoke all on function public.create_gap_activity(date,integer,uuid,text,text)
  from public, anon, authenticated;
grant execute on function public.create_gap_activity(date,integer,uuid,text,text)
  to authenticated;

commit;

