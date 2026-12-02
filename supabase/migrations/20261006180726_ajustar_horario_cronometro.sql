begin;

-- Registro de cronômetro tem início, fim e duração congelados por
-- guard_project_timer_entry, porque precisam permanecer coerentes com
-- project_timer_sessions, cuja constraint exige
-- total_seconds = stopped_at - started_at.
--
-- O guard continua valendo: o cliente não pode alterar esses campos direto,
-- senão apontamento e sessão divergiriam. Esta RPC é o único caminho
-- autorizado, e muda os dois na mesma transação.
create function public.ajustar_horario_cronometro(
 p_entry_id uuid, p_inicio timestamptz, p_fim timestamptz)
returns jsonb language plpgsql security definer set search_path='' as $$
declare e public.apontamentos; s public.project_timer_sessions; n integer; segundos numeric;
begin
 if auth.uid() is null or private.current_role() is null then
  raise exception 'Usuário sem acesso ativo'; end if;
 if p_inicio is null or p_fim is null or not isfinite(p_inicio) or not isfinite(p_fim) then
  raise exception 'Informe início e fim'; end if;
 if p_fim <= p_inicio then raise exception 'O fim precisa ser depois do início'; end if;

 -- Captura e Parar cronômetro usam este bloqueio antes de qualquer linha.
 -- SELECT FOR UPDATE primeiro inverteria a ordem e poderia travar a captura.
 perform pg_advisory_xact_lock(hashtextextended(auth.uid()::text,0));

 select * into e from public.apontamentos
  where id=p_entry_id and profile_id=auth.uid() for update;
 if not found then raise exception 'Registro não encontrado'; end if;
 if e.timer_session_id is null then raise exception 'Este registro não é de cronômetro'; end if;
 if e.status<>'finalizado' then raise exception 'Pare o cronômetro antes de ajustar o horário'; end if;

 -- Nem uma sessão originalmente única pode virar vários dias neste caminho.
 -- O limite final é exclusivo, portanto terminar exatamente à meia-noite é válido.
 if (p_inicio at time zone 'America/Sao_Paulo')::date
   <>((p_fim-interval '1 microsecond') at time zone 'America/Sao_Paulo')::date then
  raise exception 'Intervalo atravessa a virada do dia; ajuste indisponível'; end if;

 -- Sessão dividida na virada do dia tem mais de um apontamento; redistribuir
 -- por dia é outro problema e não entra por engano neste caminho.
 select count(*) into n from public.apontamentos where timer_session_id=e.timer_session_id;
 if n<>1 then raise exception 'Sessão dividida entre dias; ajuste indisponível'; end if;

 select * into s from public.project_timer_sessions
  where id=e.timer_session_id and profile_id=auth.uid() for update;
 if not found then raise exception 'Sessão do cronômetro não encontrada'; end if;

 segundos:=extract(epoch from(p_fim-p_inicio));

 -- O contexto de escrita é o que o guard reconhece como alteração autorizada.
 insert into private.project_timer_write_context(transaction_id,profile_id,entry_id)
  values(txid_current(),auth.uid(),e.id);

 update public.project_timer_sessions
  set started_at=p_inicio, stopped_at=p_fim, total_seconds=segundos,
      result=coalesce(result,'{}'::jsonb)||jsonb_build_object(
       'adjusted_at',now(),'started_at',p_inicio,'stopped_at',p_fim,
       'total_seconds',segundos)
  where id=s.id;

 update public.apontamentos
  set hora_inicio=p_inicio, hora_fim=p_fim, horas_gastas=segundos/3600.0,
      data=(p_inicio at time zone 'America/Sao_Paulo')::date
  where id=e.id;

 delete from private.project_timer_write_context
  where transaction_id=txid_current() and entry_id=e.id;

 return jsonb_build_object('entry_id',e.id,'timer_session_id',s.id,
                           'started_at',p_inicio,'stopped_at',p_fim,
                           'total_seconds',segundos);
end $$;
revoke all on function public.ajustar_horario_cronometro(uuid,timestamptz,timestamptz) from public,anon;
grant execute on function public.ajustar_horario_cronometro(uuid,timestamptz,timestamptz) to authenticated;

commit;
