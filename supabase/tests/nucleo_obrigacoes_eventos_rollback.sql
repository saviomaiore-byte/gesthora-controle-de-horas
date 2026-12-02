begin;
do $$
declare
 adm uuid:=gen_random_uuid(); emp_a uuid:=gen_random_uuid(); emp_b uuid:=gen_random_uuid();
 d uuid; other_d uuid; cliente_a uuid:=gen_random_uuid(); tipo uuid; evento uuid;
 blocked boolean; linha public.eventos;
begin
 select id into d from public.departments order by name limit 1;
 select id into other_d from public.departments where id<>d limit 1;
 insert into auth.users(id,raw_user_meta_data) values
  (adm,'{"nome":"Admin Eventos"}'),(emp_a,'{"nome":"Funcionario A Eventos"}'),(emp_b,'{"nome":"Funcionario B Eventos"}');
 update public.profiles set active=true,department_id=d,role='admin' where id=adm;
 update public.profiles set active=true,department_id=d where id=emp_a;
 update public.profiles set active=true,department_id=other_d where id=emp_b;

 -- admin cria cliente e tipo
 perform set_config('request.jwt.claim.sub',adm::text,true);
 set local role authenticated;
 insert into public.clientes(id,nome) values(cliente_a,'Cliente Teste Eventos');
 insert into public.tipos_obrigacao(id,nome) values(gen_random_uuid(),'Declaração Teste Eventos') returning id into tipo;
 reset role;

 -- emp_a (sem nenhuma relação especial com o cliente/tipo) cria um evento
 perform set_config('request.jwt.claim.sub',emp_a::text,true);
 set local role authenticated;
 insert into public.eventos(id,cliente_id,tipo_obrigacao_id,responsavel_id)
  values(gen_random_uuid(),cliente_a,tipo,emp_a) returning id into evento;
 if (select status from public.eventos where id=evento)<>'pendente' then raise exception 'FAIL status padrão errado'; end if;
 reset role;

 -- emp_b (outra pessoa, outro departamento) enxerga e edita o mesmo evento
 perform set_config('request.jwt.claim.sub',emp_b::text,true);
 set local role authenticated;
 if not exists(select 1 from public.eventos where id=evento) then raise exception 'FAIL emp_b não enxerga evento de outra pessoa'; end if;
 update public.eventos set status='em_execucao',responsavel_id=emp_b,vencimento=current_date+7 where id=evento returning * into linha;
 if not found then raise exception 'FAIL emp_b não conseguiu editar evento de outra pessoa (0 linhas afetadas)'; end if;
 if linha.status<>'em_execucao' or linha.responsavel_id<>emp_b then raise exception 'FAIL emp_b não conseguiu editar evento de outra pessoa'; end if;

 -- criador não pode ser alterado
 blocked:=false;
 begin update public.eventos set created_by=emp_b where id=evento;exception when others then blocked:=true;end;
 if (select created_by from public.eventos where id=evento)<>emp_a then blocked:=true;end if;
 if not blocked then raise exception 'FAIL criador do evento foi alterado'; end if;

 -- status inválido rejeitado
 blocked:=false;
 begin update public.eventos set status='inventado' where id=evento;exception when check_violation then blocked:=true;end;
 if not blocked then raise exception 'FAIL status inválido aceito'; end if;

 -- emp_b consegue excluir o evento (edição totalmente aberta)
 delete from public.eventos where id=evento;
 if exists(select 1 from public.eventos where id=evento) then raise exception 'FAIL evento não foi excluído'; end if;
 reset role;

 -- usuário anônimo não lê nada
 set local role anon;
 blocked:=false;
 begin perform * from public.eventos;exception when insufficient_privilege then blocked:=true;end;
 if not blocked then raise exception 'FAIL anon leu eventos'; end if;
 reset role;
end $$;
rollback;
