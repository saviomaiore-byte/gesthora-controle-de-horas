begin;
do $$
declare
 adm uuid:=gen_random_uuid(); mgr uuid:=gen_random_uuid();
 emp_a uuid:=gen_random_uuid(); emp_b uuid:=gen_random_uuid();
 empresa_test uuid:=gen_random_uuid();
 d uuid; other_d uuid; cliente_a uuid:=gen_random_uuid(); tipo uuid;
 blocked boolean;
begin
 select id into d from public.departments order by name limit 1;
 select id into other_d from public.departments where id<>d limit 1;
 insert into auth.users(id,raw_user_meta_data) values
  (adm,'{"nome":"Admin Obrigacoes"}'),(mgr,'{"nome":"Gestor Obrigacoes"}'),
  (emp_a,'{"nome":"Funcionario A"}'),(emp_b,'{"nome":"Funcionario B"}');
 update public.profiles set active=true,department_id=d,role='admin' where id=adm;
 update public.profiles set active=true,department_id=d,role='manager' where id=mgr;
 update public.profiles set active=true,department_id=d where id=emp_a;
 update public.profiles set active=true,department_id=other_d where id=emp_b;
 insert into public.empresas(id,nome,ativo,created_by) values(empresa_test,'Empresa obrigações teste',true,adm);

 -- emp_a cria um cliente pessoal
 perform set_config('request.jwt.claim.sub',emp_a::text,true);
 set local role authenticated;
 insert into public.clientes(id,nome) values(cliente_a,'Cliente Teste Obrigacoes');
 reset role;

 -- emp_b (outro departamento, sem relação de revisão) agora consegue LER o cliente de emp_a e o perfil de emp_a
 perform set_config('request.jwt.claim.sub',emp_b::text,true);
 set local role authenticated;
 if not exists(select 1 from public.clientes where id=cliente_a) then raise exception 'FAIL leitura de cliente de outro usuário bloqueada'; end if;
 if not exists(select 1 from public.profiles where id=emp_a) then raise exception 'FAIL leitura de perfil de outro usuário bloqueada'; end if;
 -- mas emp_b não pode editar/excluir o cliente de emp_a
 blocked:=false;
 begin update public.clientes set nome='Hackeado' where id=cliente_a;exception when others then blocked:=true;end;
 if (select nome from public.clientes where id=cliente_a)='Cliente Teste Obrigacoes' then blocked:=true;end if;
 if not blocked then raise exception 'FAIL emp_b editou cliente de outro usuário'; end if;

 -- emp_b (não admin/manager) não pode criar tipo de obrigação
 blocked:=false;
 begin insert into public.tipos_obrigacao(nome) values('Folha de Pagamento');exception when insufficient_privilege then blocked:=true;end;
 if not blocked then raise exception 'FAIL funcionario comum criou tipo de obrigação'; end if;
 reset role;

 -- mgr (gestor) consegue criar tipo de obrigação e vincular ao cliente
 perform set_config('request.jwt.claim.sub',mgr::text,true);
 set local role authenticated;
 insert into public.tipos_obrigacao(id,nome) values(gen_random_uuid(),'Folha de Pagamento') returning id into tipo;
 insert into public.cliente_tipos_obrigacao(cliente_id,tipo_obrigacao_id) values(cliente_a,tipo);
 reset role;

 -- nome duplicado (variação de caixa/espaço) é rejeitado
 perform set_config('request.jwt.claim.sub',mgr::text,true);
 set local role authenticated;
 blocked:=false;
 begin insert into public.tipos_obrigacao(nome) values('  folha DE pagamento  ');exception when unique_violation then blocked:=true;end;
 if not blocked then raise exception 'FAIL nome de tipo duplicado aceito'; end if;
 reset role;

 -- emp_a (funcionário comum) enxerga o catálogo e o vínculo, mas não pode editar
 perform set_config('request.jwt.claim.sub',emp_a::text,true);
 set local role authenticated;
 if not exists(select 1 from public.tipos_obrigacao where id=tipo) then raise exception 'FAIL funcionario não lê catálogo'; end if;
 if not exists(select 1 from public.cliente_tipos_obrigacao where cliente_id=cliente_a and tipo_obrigacao_id=tipo) then raise exception 'FAIL funcionario não lê vínculo'; end if;
 blocked:=false;
 begin delete from public.cliente_tipos_obrigacao where cliente_id=cliente_a and tipo_obrigacao_id=tipo;exception when insufficient_privilege then blocked:=true;end;
 if exists(select 1 from public.cliente_tipos_obrigacao where cliente_id=cliente_a and tipo_obrigacao_id=tipo) then blocked:=true;end if;
 if not blocked then raise exception 'FAIL funcionario comum desvinculou tipo de obrigação'; end if;
 reset role;

 -- usuário anônimo não lê nada
 set local role anon;
 blocked:=false;
 begin perform * from public.tipos_obrigacao;exception when insufficient_privilege then blocked:=true;end;
 if not blocked then raise exception 'FAIL anon leu tipos_obrigacao'; end if;
 reset role;
end $$;
rollback;
