create or replace function public.delete_manual_activities(p_ids uuid[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  requested_count integer;
  allowed_count integer;
  deleted_count integer;
begin
  if uid is null then
    raise exception 'Autenticação obrigatória';
  end if;

  select count(distinct id) into requested_count
  from unnest(coalesce(p_ids, array[]::uuid[])) as ids(id);

  if requested_count = 0 or requested_count <> coalesce(array_length(p_ids, 1), 0) then
    raise exception 'Lista de atividades inválida';
  end if;

  select count(*) into allowed_count
  from public.apontamentos a
  where a.id = any(p_ids)
    and a.profile_id = uid
    and a.modo = 'manual'
    and a.status = 'finalizado'
    and a.approval_status = 'aprovado'
    and not exists (
      select 1 from public.activity_daily d where d.apontamento_id = a.id
    );

  if allowed_count <> requested_count then
    raise exception 'Uma ou mais atividades não podem ser excluídas';
  end if;

  delete from public.apontamentos a
  where a.id = any(p_ids) and a.profile_id = uid;

  get diagnostics deleted_count = row_count;
  return deleted_count;
end;
$$;

revoke all on function public.delete_manual_activities(uuid[]) from public, anon;
grant execute on function public.delete_manual_activities(uuid[]) to authenticated;
