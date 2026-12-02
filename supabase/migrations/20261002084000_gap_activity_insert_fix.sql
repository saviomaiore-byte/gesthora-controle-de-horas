begin;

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
  cid uuid;
  entry uuid;
  existing uuid;
  clean text := nullif(btrim(p_atividade), '');
begin
  if uid is null or private.current_role() is null then
    raise exception 'Acesso inativo';
  end if;
  if p_gap_id is null or p_gap_id !~ '^[a-f0-9]{64}$'
     or p_day is null
     or p_day > (now() at time zone 'America/Sao_Paulo')::date
     or p_minutes is null or p_minutes < 1 or p_minutes > 1440
     or clean is null or length(clean) > 160 then
    raise exception 'Informe data, duração, atividade e lacuna válidas';
  end if;
  if p_projeto_id is not null then
    if not private.can_read_project(p_projeto_id) then
      raise exception 'Projeto sem acesso';
    end if;
    select cliente_id into cid from public.projetos
    where id=p_projeto_id and status='em_andamento';
    if cid is null then raise exception 'Projeto indisponível'; end if;
  end if;
  select id into existing from public.apontamentos
  where profile_id=uid and source_gap_id=p_gap_id;
  if existing is not null then return existing; end if;
  insert into public.apontamentos(
    profile_id,cliente_id,projeto_id,data,descricao,horas_gastas,
    modo,status,approval_status,tipo,source_gap_id
  ) values(
    uid,cid,p_projeto_id,p_day,clean,p_minutes / 60.0,
    'manual','finalizado','aprovado',
    case when p_projeto_id is null then 'interno' else 'projeto' end,
    p_gap_id
  ) returning id into entry;
  return entry;
exception when unique_violation then
  select id into existing from public.apontamentos
  where profile_id=uid and source_gap_id=p_gap_id;
  if existing is null then raise; end if;
  return existing;
end;
$$;

revoke all on function public.create_gap_activity(date,integer,uuid,text,text)
  from public,anon,authenticated;
grant execute on function public.create_gap_activity(date,integer,uuid,text,text)
  to authenticated;

commit;

