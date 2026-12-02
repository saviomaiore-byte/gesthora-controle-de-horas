-- Excluir um registro vindo da captura automática devolve o tempo para a fila
-- de revisão, em vez de apagá-lo. Espelha delete_context_confirmation (a
-- versão V1), com um passo a mais: o destino escolhido na revisão fica
-- gravado nos SEGMENTOS (review_projeto_id/review_cliente_id/
-- review_empresa_id/review_title), e é ele que faz
-- reconcile_activity_segments_for recriar o apontamento. Sem limpar os
-- segmentos, o tempo voltaria para o mesmo lugar no mesmo instante.
create function private.devolver_registro_para_revisao(p_apontamento_id uuid) returns void
language plpgsql security definer set search_path='' as $$
declare
 uid uuid:=auth.uid(); e public.apontamentos; b public.project_activity_buckets; n integer;
begin
 if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
 -- Mesma ordem de bloqueio da captura e do Parar cronômetro: ator primeiro.
 perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
 select * into e from public.apontamentos where id=p_apontamento_id and profile_id=uid for update;
 if not found then raise exception 'Registro inexistente ou sem acesso'; end if;
 if e.capture_bucket_id is null then
  raise exception 'Este registro não veio da captura automática'; end if;
 if e.timer_session_id is not null then
  raise exception 'Registro de cronômetro não volta para a fila de revisão'; end if;
 select * into b from public.project_activity_buckets
  where id=e.capture_bucket_id and profile_id=uid and apontamento_id=e.id for update;
 if not found then raise exception 'Fonte de captura do registro não encontrada'; end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text||'/'||b.device_id::text,1));
 -- activity_daily_apontamento_id_fkey é ON DELETE RESTRICT. Um dia é V1 ou V2,
 -- nunca os dois (confirm_daily_activity recusa), mas falhar explicado é
 -- melhor do que falhar por violação de chave.
 if exists(select 1 from public.activity_daily where apontamento_id=e.id) then
  raise exception 'Este registro também está ligado à coleta antiga do dia; exclua por lá'; end if;

 -- Só os segmentos que receberam destino NA REVISÃO. Segmento com projeto_id
 -- preenchido é escopo do agente: aquele tempo é atribuído automaticamente e
 -- não pertence à fila.
 update public.activity_capture_segments s set
  review_projeto_id=null,review_cliente_id=null,review_empresa_id=null,review_title=null
 where s.profile_id=uid and s.device_id=b.device_id and s.projeto_id is null
  and s.context_key=b.context_key
  and s.review_projeto_id is not distinct from b.projeto_id
  and s.review_cliente_id is not distinct from b.review_cliente_id
  and s.review_empresa_id is not distinct from b.review_empresa_id
  and s.raw_interval && tstzrange(b.day::timestamp at time zone 'America/Sao_Paulo',
    (b.day+1)::timestamp at time zone 'America/Sao_Paulo','[)');
 get diagnostics n=row_count;
 if n=0 and b.registered_at is null then
  -- Nada para desfazer na revisão: o tempo vem do escopo de projeto do agente.
  -- A reconciliação recriaria o apontamento na hora seguinte.
  raise exception 'Este tempo é atribuído ao projeto pelo próprio agente, não pela fila de revisão; mude o escopo do projeto ou use a pausa do agente';
 end if;

 -- project_activity_buckets_apontamento_id_fkey é NO ACTION: a referência sai
 -- antes do delete, como em delete_context_confirmation.
 update public.project_activity_buckets
  set apontamento_id=null,registered_at=null,updated_at=now() where id=b.id;
 delete from public.apontamentos where id=e.id and profile_id=uid;

 -- Recalcula os buckets do dia: o tempo sem destino volta a aparecer como
 -- pendente (projeto_id nulo, apontamento_id nulo, accounted_seconds > 0) —
 -- exatamente o que a fila de revisão consulta.
 perform private.reconcile_activity_segments_for(uid,b.device_id,array[b.day]);
end $$;
revoke all on function private.devolver_registro_para_revisao(uuid) from public,anon,authenticated;
grant execute on function private.devolver_registro_para_revisao(uuid) to authenticated;

create function public.devolver_registro_para_revisao(p_apontamento_id uuid) returns void
language sql security invoker set search_path='' as $$
 select private.devolver_registro_para_revisao(p_apontamento_id)
$$;
revoke all on function public.devolver_registro_para_revisao(uuid) from public,anon;
grant execute on function public.devolver_registro_para_revisao(uuid) to authenticated;

notify pgrst,'reload schema';
