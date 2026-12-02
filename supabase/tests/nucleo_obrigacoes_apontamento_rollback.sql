begin;
do $$
declare
 adm uuid:=gen_random_uuid(); emp_a uuid:=gen_random_uuid();
 d uuid; cliente_a uuid:=gen_random_uuid(); cliente_b uuid:=gen_random_uuid(); tipo uuid; evento uuid; outro_evento uuid;
 projeto uuid:=gen_random_uuid(); blocked boolean; apontamento_id uuid;
begin
 select id into d from public.departments order by name limit 1;
 insert into auth.users(id,raw_user_meta_data) values(adm,'{"nome":"Admin Apont Evento"}'),(emp_a,'{"nome":"Func Apont Evento"}');
 update public.profiles set active=true,department_id=d,role='admin' where id=adm;
 update public.profiles set active=true,department_id=d where id=emp_a;

 -- admin cria o tipo de obrigação (tipos_obrigacao_insert exige role admin/manager)
 perform set_config('request.jwt.claim.sub',adm::text,true);
 set local role authenticated;
 insert into public.tipos_obrigacao(id,nome) values(gen_random_uuid(),'Tipo Apont Evento') returning id into tipo;
 reset role;

 perform set_config('request.jwt.claim.sub',emp_a::text,true);
 set local role authenticated;
 insert into public.clientes(id,nome) values(cliente_a,'Cliente A Apont Evento');
 insert into public.clientes(id,nome) values(cliente_b,'Cliente B Apont Evento');
 insert into public.eventos(id,cliente_id,tipo_obrigacao_id,responsavel_id)
  values(gen_random_uuid(),cliente_a,tipo,emp_a) returning id into evento;
 insert into public.eventos(id,cliente_id,tipo_obrigacao_id,responsavel_id)
  values(gen_random_uuid(),cliente_b,tipo,emp_a) returning id into outro_evento;
 insert into public.projetos(id,nome,cliente_id) values(projeto,'Projeto Regressao',cliente_a);

 -- REGRESSÃO: apontamento em projeto continua inferindo cliente normalmente
 insert into public.apontamentos(id,profile_id,projeto_id,horas_gastas) values(gen_random_uuid(),emp_a,projeto,1);
 if (select cliente_id from public.apontamentos where projeto_id=projeto) is distinct from cliente_a then raise exception 'FAIL regressão: inferência de cliente por projeto quebrou'; end if;

 -- Iniciar cronômetro num evento: insert direto, igual ao que já acontece com projeto
 -- hora_inicio no passado: dentro da mesma transação now() não avança, e
 -- finalizar_apontamento (mais abaixo) precisa de hora_fim>hora_inicio.
 insert into public.apontamentos(id,profile_id,evento_id,data,modo,status,tipo,hora_inicio)
  values(gen_random_uuid(),emp_a,evento,current_date,'ponto','em_andamento','evento',now()-interval '5 minutes')
  returning id into apontamento_id;
 if (select cliente_id from public.apontamentos where id=apontamento_id) is distinct from cliente_a then raise exception 'FAIL cliente não foi inferido a partir do evento'; end if;

 -- Não dá para abrir um segundo cronômetro (de outro evento) com um já aberto
 blocked:=false;
 begin insert into public.apontamentos(profile_id,evento_id,data,modo,status,tipo,hora_inicio)
  values(emp_a,outro_evento,current_date,'ponto','em_andamento','evento',now());
 exception when unique_violation then blocked:=true;end;
 if not blocked then raise exception 'FAIL dois cronômetros abertos ao mesmo tempo'; end if;

 -- Parar com a função já existente, sem tocar em timer de projeto
 perform public.finalizar_apontamento(apontamento_id);
 if (select status from public.apontamentos where id=apontamento_id)<>'finalizado' then raise exception 'FAIL finalizar_apontamento não fechou o apontamento de evento'; end if;
 if (select horas_gastas from public.apontamentos where id=apontamento_id) is null then raise exception 'FAIL horas não calculadas ao finalizar'; end if;

 -- evento_id apontando para evento inexistente é rejeitado com mensagem específica
 blocked:=false;
 begin insert into public.apontamentos(profile_id,evento_id,data,modo,status,tipo,hora_inicio)
  values(emp_a,'00000000-0000-0000-0000-000000000000'::uuid,current_date,'ponto','em_andamento','evento',now());
 exception when raise_exception then blocked:=true;end;
 if not blocked then raise exception 'FAIL evento inexistente aceito'; end if;

 -- cliente_id explícito divergente do cliente do evento é rejeitado
 blocked:=false;
 begin insert into public.apontamentos(profile_id,evento_id,cliente_id,data,modo,horas_gastas)
  values(emp_a,evento,cliente_b,current_date,'manual',1);
 exception when raise_exception then blocked:=true;end;
 if not blocked then raise exception 'FAIL cliente divergente do evento aceito'; end if;

 -- lançamento manual direto num evento funciona (mesmo mecanismo que já existe para projeto)
 insert into public.apontamentos(profile_id,evento_id,data,modo,horas_gastas)
  values(emp_a,evento,current_date,'manual',2);
 if (select count(*) from public.apontamentos where evento_id=evento and modo='manual')<>1 then
  raise exception 'FAIL lançamento manual em evento não foi gravado'; end if;

 -- update que só troca cliente_id (sem tocar evento_id) num apontamento já
 -- vinculado a um evento também precisa ser revalidado contra o evento,
 -- não só na hora do insert/troca de evento_id
 blocked:=false;
 begin update public.apontamentos set cliente_id=cliente_b where id=apontamento_id;
 exception when raise_exception then blocked:=true;end;
 if not blocked then raise exception 'FAIL update de cliente_id em apontamento de evento não revalidou contra o evento'; end if;

 reset role;
end $$;
rollback;
