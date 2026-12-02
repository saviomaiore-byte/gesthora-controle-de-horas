begin;

-- Um cronômetro sem projeto (interno) nunca ganha project_timer_sessions —
-- essa tabela exige projeto_id not null — então o apontamento criado por ele
-- fica com timer_session_id nulo. A tela (RecordsContent.remove) só manda
-- pro delete_timer_session quando tem timer_session_id; sem ele, cai no
-- delete_apontamento_oficial, que exige modo='manual' e sempre rejeita um
-- registro modo='ponto' com "Apontamento não encontrado". Resultado: um
-- cronômetro interno finalizado e aprovado nunca podia ser excluído.
create or replace function private.delete_apontamento_oficial(p_apontamento_id uuid) returns void
language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); entry public.apontamentos; activity public.activity_daily;
begin
  if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
  perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
  select * into entry from public.apontamentos
    where id=p_apontamento_id and profile_id=uid and status='finalizado' and approval_status='aprovado'
      and (modo='manual' or (modo='ponto' and timer_session_id is null))
    for update;
  if not found then raise exception 'Apontamento não encontrado'; end if;
  select * into activity from public.activity_daily where apontamento_id=p_apontamento_id and profile_id=uid for update;
  if found then
    update public.activity_daily set confirmed_seconds=0,apontamento_id=null,projeto_id=null,review_label=null,updated_at=now()
      where profile_id=uid and day=activity.day and context_key=activity.context_key;
  end if;
  delete from public.apontamentos where id=p_apontamento_id and profile_id=uid;
end $$;

notify pgrst,'reload schema';
commit;
