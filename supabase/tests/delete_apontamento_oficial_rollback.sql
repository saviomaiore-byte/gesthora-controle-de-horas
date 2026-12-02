begin;
do $test$
declare
 uid uuid:=gen_random_uuid();
 manual_id uuid:=gen_random_uuid(); timer_avulso_id uuid:=gen_random_uuid();
 timer_sessao_id uuid:=gen_random_uuid(); sessao_id uuid:=gen_random_uuid(); projeto_id uuid:=gen_random_uuid();
 t timestamptz:=now()-interval '2 hours';
 blocked boolean;
begin
 insert into auth.users(id,raw_user_meta_data) values(uid,'{"nome":"Delete apontamento oficial rollback"}');
 update public.profiles set active=true where id=uid;
 perform set_config('request.jwt.claim.sub',uid::text,true);
 insert into public.projetos(id,nome,status,created_by) values(projeto_id,'Projeto delete rollback','em_andamento',uid);

 -- Registro manual comum: já funcionava, continua funcionando.
 insert into public.apontamentos(id,profile_id,data,descricao,modo,status,approval_status,horas_gastas,tipo)
 values(manual_id,uid,(t at time zone 'America/Sao_Paulo')::date,'Manual delete rollback','manual','finalizado','aprovado',1,'interno');

 -- Cronômetro interno (sem projeto): nunca ganha project_timer_sessions, então
 -- timer_session_id fica nulo. Esse é o caso que ficava sem exclusão possível.
 insert into public.apontamentos(id,profile_id,data,descricao,modo,status,approval_status,
  hora_inicio,hora_fim,horas_gastas,tipo)
 values(timer_avulso_id,uid,(t at time zone 'America/Sao_Paulo')::date,'Cronometro avulso delete rollback','ponto','finalizado','aprovado',
  t,t+interval '30 minutes',0.5,'interno');

 -- Cronômetro DE PROJETO (com timer_session_id): este não pode ser excluído
 -- por aqui — tem que ir por delete_timer_session, que também limpa a sessão.
 insert into public.project_timer_sessions(id,profile_id,projeto_id,original_entry_id,started_at,stopped_at,total_seconds,result)
 values(sessao_id,uid,projeto_id,timer_sessao_id,t,t+interval '30 minutes',1800,'{}'::jsonb);
 -- timer_session_id só pode ser atribuído pelo servidor (guard_project_timer_entry);
 -- a fixture precisa da mesma capacidade de escrita que a RPC real usa.
 insert into private.project_timer_write_context(transaction_id,profile_id,entry_id)
  values(txid_current(),uid,timer_sessao_id);
 insert into public.apontamentos(id,profile_id,data,descricao,modo,status,approval_status,
  hora_inicio,hora_fim,horas_gastas,tipo,projeto_id,timer_session_id)
 values(timer_sessao_id,uid,(t at time zone 'America/Sao_Paulo')::date,'Cronometro de projeto delete rollback','ponto','finalizado','aprovado',
  t,t+interval '30 minutes',0.5,'projeto',projeto_id,sessao_id);
 delete from private.project_timer_write_context where transaction_id=txid_current() and entry_id=timer_sessao_id;

 set local role authenticated;

 perform public.delete_apontamento_oficial(manual_id);
 if exists(select 1 from public.apontamentos where id=manual_id) then
  raise exception 'FAIL registro manual nao foi excluido'; end if;

 perform public.delete_apontamento_oficial(timer_avulso_id);
 if exists(select 1 from public.apontamentos where id=timer_avulso_id) then
  raise exception 'FAIL cronometro avulso (sem sessao) nao foi excluido'; end if;

 blocked:=false;
 begin perform public.delete_apontamento_oficial(timer_sessao_id);
 exception when others then blocked:=true; end;
 if not blocked then raise exception 'FAIL cronometro de projeto (com sessao) foi excluido por aqui; devia exigir delete_timer_session'; end if;
 if not exists(select 1 from public.apontamentos where id=timer_sessao_id) then
  raise exception 'FAIL cronometro de projeto foi removido mesmo tendo sido recusado'; end if;

 reset role;
end $test$;
rollback;
