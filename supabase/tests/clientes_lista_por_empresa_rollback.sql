begin;
do $test$
declare
 empresa_a uuid:=gen_random_uuid(); empresa_b uuid:=gen_random_uuid();
 dono_a uuid:=gen_random_uuid(); colega_a uuid:=gen_random_uuid();
 colega_b uuid:=gen_random_uuid(); sem_empresa uuid:=gen_random_uuid(); administrador uuid:=gen_random_uuid();
 cliente_a uuid:=gen_random_uuid();
begin
 insert into auth.users(id,raw_user_meta_data) values
  (dono_a,'{"nome":"Dono empresa A"}'),(colega_a,'{"nome":"Colega empresa A"}'),
  (colega_b,'{"nome":"Colega empresa B"}'),(sem_empresa,'{"nome":"Sem empresa"}'),
  (administrador,'{"nome":"Admin"}');
 insert into public.empresas(id,nome,ativo,created_by) values
  (empresa_a,'Empresa A teste',true,dono_a),(empresa_b,'Empresa B teste',true,dono_a);
 update public.profiles set active=true,empresa_id=empresa_a where id in (dono_a,colega_a);
 update public.profiles set active=true,empresa_id=empresa_b where id=colega_b;
 update public.profiles set active=true,empresa_id=null where id=sem_empresa;
 update public.profiles set active=true,role='admin',empresa_id=null where id=administrador;

 perform set_config('request.jwt.claim.sub',dono_a::text,true);
 set local role authenticated;
 insert into public.clientes(id,nome,created_by) values(cliente_a,'Cliente da empresa A',dono_a);
 -- can_read_client continua amplo (RLS/aprovação/carteiras/obrigações
 -- dependem disso); só a lista de Cadastros usa o filtro de empresa.
 if not private.can_read_client(cliente_a) then raise exception 'FAIL can_read_client deixou de ser amplo (dono)'; end if;
 if not private.can_read_client_in_company(cliente_a) then raise exception 'FAIL dono nao consegue ler o proprio cliente na lista'; end if;
 if not exists(select 1 from public.vw_clientes_lista_empresa where id=cliente_a) then
  raise exception 'FAIL dono nao ve o proprio cliente na view da lista'; end if;
 reset role;

 perform set_config('request.jwt.claim.sub',colega_a::text,true);
 set local role authenticated;
 if not private.can_read_client_in_company(cliente_a) then raise exception 'FAIL colega da mesma empresa nao consegue ler o cliente na lista'; end if;
 if not exists(select 1 from public.vw_clientes_lista_empresa where id=cliente_a) then
  raise exception 'FAIL colega da mesma empresa nao ve o cliente na view da lista'; end if;
 reset role;

 perform set_config('request.jwt.claim.sub',colega_b::text,true);
 set local role authenticated;
 -- can_read_client (amplo) continua permitindo — só a lista de empresa bloqueia.
 if not private.can_read_client(cliente_a) then raise exception 'FAIL can_read_client deixou de ser amplo (colega de outra empresa)'; end if;
 if private.can_read_client_in_company(cliente_a) then raise exception 'FAIL colega de outra empresa conseguiu ler o cliente na lista'; end if;
 if exists(select 1 from public.vw_clientes_lista_empresa where id=cliente_a) then
  raise exception 'FAIL colega de outra empresa viu o cliente na view da lista'; end if;
 reset role;

 perform set_config('request.jwt.claim.sub',sem_empresa::text,true);
 set local role authenticated;
 if private.can_read_client_in_company(cliente_a) then raise exception 'FAIL usuario sem empresa conseguiu ler cliente alheio na lista'; end if;
 reset role;

 -- Desde 20261119121134, admin deixou de ser global: só lê clientes da própria empresa.
 perform set_config('request.jwt.claim.sub',administrador::text,true);
 set local role authenticated;
 if private.can_read_client_in_company(cliente_a) then raise exception 'FAIL administrador sem empresa leu cliente da empresa A'; end if;
 reset role;
 update public.profiles set empresa_id=empresa_b where id=administrador;
 set local role authenticated;
 if private.can_read_client_in_company(cliente_a) then raise exception 'FAIL administrador da empresa B leu cliente da empresa A'; end if;
 reset role;
 update public.profiles set empresa_id=empresa_a where id=administrador;
 set local role authenticated;
 if not private.can_read_client_in_company(cliente_a) then raise exception 'FAIL administrador da empresa A nao le cliente da propria empresa'; end if;
 reset role;
end $test$;
rollback;
