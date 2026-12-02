begin;

-- Substitui parar_cronometro_generico (só projeto) por uma versão que cobre
-- os quatro destinos possíveis ao parar um cronômetro iniciado fora da
-- página de um projeto (tela de Registros): projeto, cliente, empresa ou
-- interno. Só o caso "projeto" precisa da dança de atribuir e then chamar
-- stop_project_timer (timer_session_is_manual_project exige projeto_id em
-- toda linha de sessão); os outros três nunca criam sessão — são apenas um
-- apontamento 'ponto' comum finalizado direto, como finalizar_apontamento já
-- faz no seu caminho simples.
drop function if exists private.parar_cronometro_generico(uuid,text,text,uuid);
drop function if exists public.parar_cronometro_generico(uuid,text,text,uuid);

create function private.finalizar_cronometro_generico(
  p_entry_id uuid, p_titulo text, p_detalhe text,
  p_projeto_id uuid default null, p_cliente_id uuid default null, p_empresa_id uuid default null
) returns void language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); entry public.apontamentos; dest private.activity_destination; session_id uuid; membro record;
begin
  if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
  perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
  select * into entry from public.apontamentos
    where id=p_entry_id and profile_id=uid and modo='ponto' and status='em_andamento' and projeto_id is null
    for update;
  if not found then raise exception 'Cronômetro não encontrado'; end if;
  dest:=private.resolve_activity_destination(p_projeto_id,p_cliente_id,p_empresa_id);
  if p_projeto_id is not null then
    -- old.timer_session_id ainda é null aqui, então o guard trata esta troca
    -- como início de cronômetro de projeto (não como alteração restrita).
    update public.apontamentos set projeto_id=p_projeto_id where id=p_entry_id and profile_id=uid;
    perform private.stop_project_timer(p_entry_id);
    select timer_session_id into session_id from public.apontamentos where id=p_entry_id;
    for membro in select id from public.apontamentos where timer_session_id=session_id and profile_id=uid loop
      update public.apontamentos set descricao=nullif(btrim(p_titulo),''),detalhe=nullif(btrim(p_detalhe),'') where id=membro.id;
    end loop;
  else
    if entry.hora_inicio>=clock_timestamp() then raise exception 'Intervalo do cronômetro inválido'; end if;
    update public.apontamentos set cliente_id=dest.cliente_id,empresa_id=dest.empresa_id,tipo=dest.tipo,
      descricao=nullif(btrim(p_titulo),''),detalhe=nullif(btrim(p_detalhe),''),
      status='finalizado',hora_fim=clock_timestamp()
     where id=p_entry_id and profile_id=uid and status='em_andamento';
  end if;
end $$;
revoke all on function private.finalizar_cronometro_generico(uuid,text,text,uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function private.finalizar_cronometro_generico(uuid,text,text,uuid,uuid,uuid) to authenticated;
create function public.finalizar_cronometro_generico(
  p_entry_id uuid, p_titulo text, p_detalhe text,
  p_projeto_id uuid default null, p_cliente_id uuid default null, p_empresa_id uuid default null
) returns void language sql security invoker set search_path='' as $$
 select private.finalizar_cronometro_generico(p_entry_id,p_titulo,p_detalhe,p_projeto_id,p_cliente_id,p_empresa_id) $$;
revoke all on function public.finalizar_cronometro_generico(uuid,text,text,uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function public.finalizar_cronometro_generico(uuid,text,text,uuid,uuid,uuid) to authenticated;
notify pgrst,'reload schema';

commit;
