begin;
do $$
declare
 adm uuid:=gen_random_uuid(); adm_inativo uuid:=gen_random_uuid();
 emp uuid:=gen_random_uuid(); mgr uuid:=gen_random_uuid();
 alvo uuid:=gen_random_uuid();
 d uuid; outro_d uuid;
 blocked boolean; linha public.profiles;
begin
 select id into d from public.departments order by name limit 1;
 select id into outro_d from public.departments where id<>d limit 1;
 insert into auth.users(id,email,raw_user_meta_data) values
  (adm,'admin-rollback@teste.local','{"nome":"Admin Rollback"}'),
  (adm_inativo,'admin-inativo-rollback@teste.local','{"nome":"Admin Inativo Rollback"}'),
  (emp,'emp-rollback@teste.local','{"nome":"Funcionario Rollback"}'),
  (mgr,'mgr-rollback@teste.local','{"nome":"Gestor Rollback"}'),
  (alvo,'alvo-rollback@teste.local','{"nome":"Alvo Rollback"}');
 update public.profiles set active=true,department_id=d,role='admin' where id in(adm,adm_inativo);
 update public.profiles set active=false where id=adm_inativo;
 update public.profiles set active=true,department_id=d,role='employee' where id=emp;
 update public.profiles set active=true,department_id=d,role='manager' where id=mgr;
 update public.profiles set active=true,department_id=d where id=alvo;

 -- não-admin bloqueado em ambas as funções
 perform set_config('request.jwt.claim.sub',emp::text,true);
 set local role authenticated;
 blocked:=false;
 begin perform * from public.admin_list_profiles();exception when raise_exception then blocked:=true;end;
 if not blocked then raise exception 'FAIL employee lista perfis'; end if;
 blocked:=false;
 begin perform public.admin_update_profile(alvo,'Novo Nome','manager',d,true);exception when raise_exception then blocked:=true;end;
 if not blocked then raise exception 'FAIL employee edita perfil'; end if;
 reset role;

 -- admin desativado bloqueado igual não-admin
 perform set_config('request.jwt.claim.sub',adm_inativo::text,true);
 set local role authenticated;
 blocked:=false;
 begin perform * from public.admin_list_profiles();exception when raise_exception then blocked:=true;end;
 if not blocked then raise exception 'FAIL admin inativo lista perfis'; end if;
 reset role;

 -- admin ativo consegue listar e editar outro usuário
 perform set_config('request.jwt.claim.sub',adm::text,true);
 set local role authenticated;
 if (select count(*) from public.admin_list_profiles())<5 then raise exception 'FAIL admin não vê todos os perfis'; end if;
 linha:=public.admin_update_profile(alvo,'Alvo Renomeado','manager',outro_d,true);
 if linha.full_name<>'Alvo Renomeado' or linha.role<>'manager' or linha.department_id<>outro_d then
  raise exception 'FAIL edição não aplicada corretamente';
 end if;

 -- admin não pode alterar a própria conta por essa função
 blocked:=false;
 begin perform public.admin_update_profile(adm,'Admin Renomeado','employee',d,false);exception when raise_exception then blocked:=true;end;
 if not blocked then raise exception 'FAIL admin editou a própria conta'; end if;

 -- papel inválido rejeitado
 blocked:=false;
 begin perform public.admin_update_profile(alvo,'Alvo Renomeado','ADMIN',d,true);exception when raise_exception then blocked:=true;end;
 if not blocked then raise exception 'FAIL papel invalido aceito'; end if;

 -- departamento inexistente rejeitado
 blocked:=false;
 begin perform public.admin_update_profile(alvo,'Alvo Renomeado','manager','00000000-0000-0000-0000-000000000000'::uuid,true);exception when raise_exception then blocked:=true;end;
 if not blocked then raise exception 'FAIL departamento inexistente aceito'; end if;

 reset role;
end $$;
rollback;
