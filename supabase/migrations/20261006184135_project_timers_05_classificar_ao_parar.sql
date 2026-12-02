begin;

-- Fluxo revisado do cronômetro: iniciar não pergunta nada (começa na hora);
-- a classificação (nome, descrição e, se preciso, trocar de projeto) acontece
-- só ao parar. O cronômetro sempre pertence a um projeto — timer_session_is_
-- manual_project já exige isso — então o único "destino" possível aqui é
-- trocar de projeto, não interno/cliente/empresa como na tela Meu dia.
create function private.classificar_cronometro_parado(
  p_entry_id uuid, p_titulo text, p_detalhe text, p_projeto_id uuid
) returns void language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); entry public.apontamentos; dest private.activity_destination; membro record;
begin
  if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
  if p_projeto_id is null then raise exception 'Escolha um projeto'; end if;
  perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
  select * into entry from public.apontamentos
    where id=p_entry_id and profile_id=uid and modo='ponto' and status='finalizado' and approval_status='rascunho'
    for update;
  if not found or entry.timer_session_id is null then raise exception 'Registro de cronômetro não encontrado'; end if;
  -- resolve_activity_destination deriva cliente_id/empresa_id do próprio
  -- projeto escolhido; não há caminho para interno/cliente/empresa isolados
  -- aqui, só projeto a projeto.
  dest:=private.resolve_activity_destination(p_projeto_id,null,null);
  for membro in select id from public.apontamentos where timer_session_id=entry.timer_session_id and profile_id=uid for update loop
    insert into private.project_timer_write_context values(txid_current(),uid,membro.id);
    update public.apontamentos set projeto_id=p_projeto_id,cliente_id=dest.cliente_id,empresa_id=dest.empresa_id,tipo=dest.tipo,
      descricao=nullif(btrim(p_titulo),''),detalhe=nullif(btrim(p_detalhe),'')
      where id=membro.id;
    delete from private.project_timer_write_context where transaction_id=txid_current() and profile_id=uid and entry_id=membro.id;
  end loop;
end $$;
revoke all on function private.classificar_cronometro_parado(uuid,text,text,uuid) from public,anon,authenticated;
grant execute on function private.classificar_cronometro_parado(uuid,text,text,uuid) to authenticated;
create function public.classificar_cronometro_parado(
  p_entry_id uuid, p_titulo text, p_detalhe text, p_projeto_id uuid
) returns void language sql security invoker set search_path='' as $$
 select private.classificar_cronometro_parado(p_entry_id,p_titulo,p_detalhe,p_projeto_id) $$;
revoke all on function public.classificar_cronometro_parado(uuid,text,text,uuid) from public,anon,authenticated;
grant execute on function public.classificar_cronometro_parado(uuid,text,text,uuid) to authenticated;
notify pgrst,'reload schema';

commit;
