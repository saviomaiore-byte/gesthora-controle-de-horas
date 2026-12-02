begin;
do $test$
declare
 empresa_a uuid := gen_random_uuid(); empresa_b uuid := gen_random_uuid();
 dono_a uuid := gen_random_uuid(); colega_a uuid := gen_random_uuid(); sem_empresa uuid := gen_random_uuid();
 colega_b uuid := gen_random_uuid(); gestor_b uuid := gen_random_uuid(); admin_id uuid := gen_random_uuid();
 cliente_a uuid := gen_random_uuid(); cliente_b uuid := gen_random_uuid();
 n integer; cpf_lido text; rg_lido text; bloqueado boolean;
begin
 insert into auth.users(id, raw_user_meta_data) values
  (dono_a, '{"nome":"Dono A teste"}'),
  (colega_a, '{"nome":"Colega A teste"}'),
  (sem_empresa, '{"nome":"Sem empresa teste"}'),
  (colega_b, '{"nome":"Colaborador B teste"}'),
  (gestor_b, '{"nome":"Gestor B teste"}'),
  (admin_id, '{"nome":"Admin teste"}');
 insert into public.empresas(id,nome,ativo,created_by) values
  (empresa_a,'Empresa A teste',true,dono_a),
  (empresa_b,'Empresa B teste',true,dono_a);
 update public.profiles set active=true,role='employee',empresa_id=empresa_a where id in (dono_a,colega_a);
 update public.profiles set active=true,role='employee',empresa_id=null where id=sem_empresa;
 update public.profiles set active=true,role='employee',empresa_id=empresa_b where id=colega_b;
 update public.profiles set active=true,role='manager',empresa_id=empresa_b where id=gestor_b;
 update public.profiles set active=true,role='admin',empresa_id=null where id=admin_id;

 perform set_config('request.jwt.claim.sub',dono_a::text,true);
 set local role authenticated;
 insert into public.clientes(id,nome,cpf,rg,created_by)
 values(cliente_a,'Cliente A teste','CPF-A-NAO-REAL','RG-A-NAO-REAL',dono_a);
 reset role;

 perform set_config('request.jwt.claim.sub',colega_b::text,true);
 set local role authenticated;
 insert into public.clientes(id,nome,cpf,rg,created_by)
 values(cliente_b,'Cliente B teste','CPF-B-NAO-REAL','RG-B-NAO-REAL',colega_b);
 reset role;

 -- Titular e colega da mesma empresa podem ler pela tabela e pelas duas views.
 perform set_config('request.jwt.claim.sub',colega_a::text,true);
 set local role authenticated;
 if not exists(select 1 from public.clientes where id=cliente_a) then raise exception 'FAIL colega da mesma empresa não leu tabela'; end if;
 if not exists(select 1 from public.vw_clientes_detalhe where id=cliente_a) then raise exception 'FAIL colega da mesma empresa não leu detalhe'; end if;
 if not exists(select 1 from public.vw_clientes_lista_empresa where id=cliente_a) then raise exception 'FAIL colega da mesma empresa não leu lista'; end if;
 reset role;

 -- Outra empresa não pode enumerar detalhes por tabela ou view.
 perform set_config('request.jwt.claim.sub',colega_b::text,true);
 set local role authenticated;
 if exists(select 1 from public.clientes where id=cliente_a) then raise exception 'FAIL outra empresa leu tabela'; end if;
 if exists(select 1 from public.vw_clientes_detalhe where id=cliente_a) then raise exception 'FAIL outra empresa leu detalhe'; end if;
 if exists(select 1 from public.vw_clientes_lista_empresa where id=cliente_a) then raise exception 'FAIL outra empresa leu lista'; end if;
 bloqueado := false;
 begin perform cpf from public.clientes where id=cliente_b; exception when insufficient_privilege then bloqueado := true; end;
 if not bloqueado then raise exception 'FAIL leitura direta de CPF pela tabela não foi bloqueada'; end if;
 reset role;

 -- With multiple active companies, an unassigned profile has no cross-company scope.
 perform set_config('request.jwt.claim.sub',sem_empresa::text,true);
 set local role authenticated;
 if exists(select 1 from public.clientes where id=cliente_a) then raise exception 'FAIL perfil sem empresa leu tabela'; end if;
 if exists(select 1 from public.vw_clientes_detalhe where id=cliente_a) then raise exception 'FAIL perfil sem empresa leu detalhe'; end if;
 reset role;

 -- Gestor vê a empresa dele e CPF/RG apenas pela view segura.
 perform set_config('request.jwt.claim.sub',gestor_b::text,true);
 set local role authenticated;
 select cpf,rg into cpf_lido,rg_lido from public.vw_clientes_detalhe where id=cliente_b;
 if cpf_lido <> 'CPF-B-NAO-REAL' or rg_lido <> 'RG-B-NAO-REAL' then raise exception 'FAIL gestor não recebeu CPF/RG do próprio escopo'; end if;
 if exists(select 1 from public.vw_clientes_detalhe where id=cliente_a) then raise exception 'FAIL gestor leu cliente de outra empresa'; end if;
 reset role;

 -- Administrador mantém acesso global e dados completos pela view.
 perform set_config('request.jwt.claim.sub',admin_id::text,true);
 set local role authenticated;
 select count(*) into n from public.vw_clientes_detalhe where id in (cliente_a,cliente_b);
 if n <> 2 then raise exception 'FAIL admin não leu clientes das duas empresas'; end if;
 select cpf into cpf_lido from public.vw_clientes_detalhe where id=cliente_a;
 if cpf_lido <> 'CPF-A-NAO-REAL' then raise exception 'FAIL admin não recebeu CPF pela view'; end if;
 reset role;
end
$test$;
rollback;
