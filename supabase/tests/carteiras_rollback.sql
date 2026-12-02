begin;
do $$
declare
 emp_a uuid:=gen_random_uuid(); emp_b uuid:=gen_random_uuid();
 empresa_test uuid:=gen_random_uuid();
 d uuid; cliente_a uuid:=gen_random_uuid(); cliente_b uuid:=gen_random_uuid(); cliente_c uuid:=gen_random_uuid();
 tipo uuid; carteira uuid; carteira_vazia uuid;
 blocked boolean; n integer;
begin
 select id into d from public.departments order by name limit 1;
 insert into auth.users(id,raw_user_meta_data) values
  (emp_a,'{"nome":"Func A Carteiras"}'),(emp_b,'{"nome":"Func B Carteiras"}');
 update public.profiles set active=true,department_id=d,role='manager' where id=emp_a;
 update public.profiles set active=true,department_id=d where id=emp_b;
 insert into public.empresas(id,nome,ativo,created_by) values(empresa_test,'Empresa carteiras teste',true,emp_a);
 -- Desde 20261119121134, carteiras são compartilhadas só dentro da mesma empresa.
 update public.profiles set empresa_id=empresa_test where id in(emp_a,emp_b);

 perform set_config('request.jwt.claim.sub',emp_a::text,true);
 set local role authenticated;
 insert into public.clientes(id,nome) values(cliente_a,'Cliente A Carteiras');
 insert into public.clientes(id,nome) values(cliente_b,'Cliente B Carteiras');
 insert into public.clientes(id,nome) values(cliente_c,'Cliente C Carteiras');
 insert into public.tipos_obrigacao(id,nome) values(gen_random_uuid(),'Tipo Carteiras') returning id into tipo;

 -- emp_a cria uma carteira e adiciona os dois clientes
 insert into public.carteiras(id,nome) values(gen_random_uuid(),'Carteira Teste') returning id into carteira;
 insert into public.carteira_clientes(carteira_id,cliente_id) values(carteira,cliente_a),(carteira,cliente_b);

 -- nome duplicado (variação de caixa/espaço) é rejeitado
 blocked:=false;
 begin insert into public.carteiras(nome) values('  carteira TESTE  ');exception when unique_violation then blocked:=true;end;
 if not blocked then raise exception 'FAIL nome de carteira duplicado aceito'; end if;
 reset role;

 -- emp_b (sem nenhuma relação com os clientes ou com a carteira) consegue ler, adicionar/remover vínculo, e rodar a criação em lote
 perform set_config('request.jwt.claim.sub',emp_b::text,true);
 set local role authenticated;
 if not exists(select 1 from public.carteiras where id=carteira) then raise exception 'FAIL emp_b não lê carteira de outra pessoa'; end if;

 if (select count(*) from public.criar_eventos_carteira(carteira,tipo,emp_b,current_date+5))<>2 then
  raise exception 'FAIL criação em lote não gerou um evento por cliente';
 end if;
 if (select count(*) from public.eventos where tipo_obrigacao_id=tipo and responsavel_id=emp_b and vencimento=current_date+5)<>2 then
  raise exception 'FAIL eventos em lote não gravados corretamente';
 end if;

 -- emp_b (funcionário comum, sem papel elevado) consegue adicionar um cliente à carteira de outra pessoa
 insert into public.carteira_clientes(carteira_id,cliente_id) values(carteira,cliente_c);
 if not exists(select 1 from public.carteira_clientes where carteira_id=carteira and cliente_id=cliente_c) then
  raise exception 'FAIL emp_b (funcionário comum) não conseguiu adicionar cliente à carteira de outra pessoa';
 end if;

 -- responsável inválido é rejeitado com mensagem específica, não erro cru de chave estrangeira
 blocked:=false;
 begin perform * from public.criar_eventos_carteira(carteira,tipo,'00000000-0000-0000-0000-000000000000'::uuid,null);exception when raise_exception then blocked:=true;end;
 if not blocked then raise exception 'FAIL responsável inválido aceito'; end if;

 -- carteira vazia é rejeitada
 insert into public.carteiras(id,nome) values(gen_random_uuid(),'Carteira Vazia Teste') returning id into carteira_vazia;
 blocked:=false;
 begin perform * from public.criar_eventos_carteira(carteira_vazia,tipo,emp_b,null);exception when raise_exception then blocked:=true;end;
 if not blocked then raise exception 'FAIL carteira vazia aceita'; end if;

 -- emp_b remove um cliente da carteira de emp_a (sem restrição de dono)
 delete from public.carteira_clientes where carteira_id=carteira and cliente_id=cliente_b;
 if exists(select 1 from public.carteira_clientes where carteira_id=carteira and cliente_id=cliente_b) then
  raise exception 'FAIL emp_b não conseguiu remover vínculo de carteira de outra pessoa';
 end if;

 -- excluir a carteira remove os vínculos (cascade) sem apagar o cliente
 delete from public.carteiras where id=carteira;
 select count(*) into n from public.carteira_clientes where carteira_id=carteira;
 if n<>0 then raise exception 'FAIL vínculos não foram removidos em cascata'; end if;
 if not exists(select 1 from public.clientes where id=cliente_a) then raise exception 'FAIL cliente foi apagado junto com a carteira'; end if;
 reset role;

 -- usuário anônimo não lê nada
 set local role anon;
 blocked:=false;
 begin perform * from public.carteiras;exception when insufficient_privilege then blocked:=true;end;
 if not blocked then raise exception 'FAIL anon leu carteiras'; end if;
 reset role;
end $$;
rollback;
