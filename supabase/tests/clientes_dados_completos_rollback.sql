begin;
do $$
declare
 admin_id uuid:=gen_random_uuid(); manager_id uuid:=gen_random_uuid(); emp_id uuid:=gen_random_uuid();
 empresa_test uuid:=gen_random_uuid();
 inactive_id uuid:=gen_random_uuid();
 d uuid; cliente uuid:=gen_random_uuid(); n integer;
 blocked boolean; cpf_lido text; rg_lido text; telefone_lido text; nome_lido text; cnpj_lido text;
begin
 select id into d from public.departments order by name limit 1;
 insert into auth.users(id,raw_user_meta_data) values
  (admin_id,'{"nome":"Admin Clientes"}'),(manager_id,'{"nome":"Manager Clientes"}'),
  (emp_id,'{"nome":"Func Clientes"}'),(inactive_id,'{"nome":"Inativo Clientes"}');
 update public.profiles set active=true,department_id=d where id in(admin_id,manager_id,emp_id);
 update public.profiles set role='admin' where id=admin_id;
 update public.profiles set role='manager' where id=manager_id;
 update public.profiles set active=false where id=inactive_id;
 insert into public.empresas(id,nome,ativo,created_by) values(empresa_test,'Empresa clientes teste',true,admin_id);
 update public.profiles set empresa_id=empresa_test where id=admin_id;

 perform set_config('request.jwt.claim.sub',admin_id::text,true);
 set local role authenticated;
 insert into public.clientes(id,nome,cnpj,cpf,rg,telefone,estado_civil,data_nascimento,contrato)
  values(cliente,'Cliente Teste','11.111.111/0001-11','123.456.789-00','MG 1234567 SSP','34 99999-9999','CASADO','1980-01-01','PJ');

 -- ninguém lê cpf/rg direto da tabela, nem admin
 blocked:=false;
 begin perform cpf from public.clientes where id=cliente; exception when insufficient_privilege then blocked:=true; end;
 if not blocked then raise exception 'FAIL admin leu cpf direto da tabela clientes'; end if;
 blocked:=false;
 begin perform rg from public.clientes where id=cliente; exception when insufficient_privilege then blocked:=true; end;
 if not blocked then raise exception 'FAIL admin leu rg direto da tabela clientes'; end if;

 -- admin vê cpf/rg reais pela view, e os campos abertos também
 select cpf,rg,telefone into cpf_lido,rg_lido,telefone_lido from public.vw_clientes_detalhe where id=cliente;
 if cpf_lido is distinct from '123.456.789-00' then raise exception 'FAIL admin não viu cpf real pela view'; end if;
 if rg_lido is distinct from 'MG 1234567 SSP' then raise exception 'FAIL admin não viu rg real pela view'; end if;
 if telefone_lido is distinct from '34 99999-9999' then raise exception 'FAIL admin não viu telefone pela view'; end if;
 reset role;

 -- manager também vê cpf/rg reais
 perform set_config('request.jwt.claim.sub',manager_id::text,true);
 set local role authenticated;
 select cpf,rg into cpf_lido,rg_lido from public.vw_clientes_detalhe where id=cliente;
 if cpf_lido is distinct from '123.456.789-00' then raise exception 'FAIL manager não viu cpf real pela view'; end if;
 if rg_lido is distinct from 'MG 1234567 SSP' then raise exception 'FAIL manager não viu rg real pela view'; end if;
 reset role;

 -- funcionário comum vê cpf/rg null, mas o resto normal, e não lê a coluna crua
 perform set_config('request.jwt.claim.sub',emp_id::text,true);
 set local role authenticated;
 select cpf,rg,telefone into cpf_lido,rg_lido,telefone_lido from public.vw_clientes_detalhe where id=cliente;
 if cpf_lido is not null then raise exception 'FAIL funcionário comum viu cpf real'; end if;
 if rg_lido is not null then raise exception 'FAIL funcionário comum viu rg real'; end if;
 if telefone_lido is distinct from '34 99999-9999' then raise exception 'FAIL funcionário comum não viu telefone (deveria ser aberto)'; end if;
 blocked:=false;
 begin perform cpf from public.clientes where id=cliente; exception when insufficient_privilege then blocked:=true; end;
 if not blocked then raise exception 'FAIL funcionário comum leu cpf direto da tabela'; end if;

 -- mas as colunas não sensíveis continuam legíveis direto da tabela, não só pela view
 select nome,cnpj into nome_lido,cnpj_lido from public.clientes where id=cliente;
 if nome_lido is distinct from 'Cliente Teste' then raise exception 'FAIL funcionário comum não leu nome direto da tabela'; end if;
 if cnpj_lido is distinct from '11.111.111/0001-11' then raise exception 'FAIL funcionário comum não leu cnpj direto da tabela'; end if;
 reset role;

 -- contrato só aceita PJ/PF/null — string vazia tem que ser rejeitada
 perform set_config('request.jwt.claim.sub',admin_id::text,true);
 set local role authenticated;
 blocked:=false;
 begin
  update public.clientes set contrato='' where id=cliente;
 exception when check_violation then blocked:=true;
 end;
 if not blocked then raise exception 'FAIL contrato vazio foi aceito (deveria violar a constraint)'; end if;
 reset role;

 -- usuário inativo não lê nada
 perform set_config('request.jwt.claim.sub',inactive_id::text,true);
 set local role authenticated;
 select count(*) into n from public.vw_clientes_detalhe;
 if n<>0 then raise exception 'FAIL usuário inativo viu % clientes',n; end if;
 reset role;

 -- anônimo não lê nada
 set local role anon;
 blocked:=false;
 begin perform * from public.vw_clientes_detalhe; exception when insufficient_privilege then blocked:=true; end;
 if not blocked then raise exception 'FAIL anon leu a view de clientes'; end if;
 reset role;
end $$;
rollback;
