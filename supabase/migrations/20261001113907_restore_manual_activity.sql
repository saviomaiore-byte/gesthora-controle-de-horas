begin;
create or replace function public.create_manual_activity(
  p_day date, p_minutes integer, p_projeto_id uuid, p_atividade text
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  cid uuid;
  entry uuid;
  clean text := nullif(btrim(p_atividade), '');
begin
  if uid is null or private.current_role() is null then
    raise exception 'Acesso inativo';
  end if;
  if p_day is null
     or p_day > (now() at time zone 'America/Sao_Paulo')::date
     or p_minutes is null or p_minutes < 1 or p_minutes > 1440
     or clean is null or length(clean) > 160 then
    raise exception 'Informe data, duração e atividade válida';
  end if;
  if p_projeto_id is not null then
    if not private.can_read_project(p_projeto_id) then
      raise exception 'Projeto sem acesso';
    end if;
    select cliente_id into cid from public.projetos
    where id = p_projeto_id and status = 'em_andamento';
    if cid is null then raise exception 'Projeto indisponível'; end if;
  end if;
  insert into public.apontamentos(
    profile_id, cliente_id, projeto_id, data, descricao,
    horas_gastas, modo, status, approval_status, tipo
  ) values(
    uid, cid, p_projeto_id, p_day, clean, p_minutes / 60.0,
    'manual', 'finalizado', 'aprovado',
    case when p_projeto_id is null then 'interno' else 'projeto' end
  ) returning id into entry;
  return entry;
end;
$$;
revoke all on function public.create_manual_activity(date,integer,uuid,text)
  from public, anon, authenticated;
grant execute on function public.create_manual_activity(date,integer,uuid,text)
  to authenticated;
commit;
