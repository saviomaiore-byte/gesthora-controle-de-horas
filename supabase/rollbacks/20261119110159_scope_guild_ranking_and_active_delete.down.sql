-- Reversão de 20261119110159_scope_guild_ranking_and_active_delete.
-- Definições capturadas da produção (SEU-PROJETO) em 19/11/2026, antes de aplicar.
-- ATENÇÃO: o ranking volta a mostrar pessoas de todas as empresas.
-- Não fica em supabase/migrations de propósito: não deve rodar automaticamente.
begin;

create or replace function public.get_guild_ranking()
 returns table(rank_position bigint, display_name text, minutes bigint, is_current boolean)
 language sql
 stable security definer
 set search_path to ''
as $function$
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
$function$;

create or replace function public.delete_manual_activities(p_ids uuid[])
 returns integer
 language plpgsql
 security definer
 set search_path to ''
as $function$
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
$function$;

notify pgrst, 'reload schema';
commit;
