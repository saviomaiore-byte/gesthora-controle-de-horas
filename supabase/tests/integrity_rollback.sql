begin;
do $$
declare a uuid:=gen_random_uuid(); d uuid; c uuid:=gen_random_uuid(); c2 uuid:=gen_random_uuid();p uuid:=gen_random_uuid();e uuid:=gen_random_uuid();blocked boolean;
begin
 select id into d from public.departments limit 1;
 insert into auth.users(id,raw_user_meta_data) values(a,'{"nome":"SQL rollback fixture"}');
 update public.profiles set role='admin',active=true,department_id=d where id=a;
 -- Desde 20261119121134, admin só revisa perfis da própria empresa.
 with emp as (insert into public.empresas(nome,ativo,created_by) values('Empresa integrity teste',true,a) returning id)
 update public.profiles set empresa_id=(select id from emp) where id=a;
 perform set_config('request.jwt.claim.sub',a::text,true);
 set local role authenticated;
 insert into public.clientes(id,nome) values(c,'TEST C'),(c2,'TEST C2');
 insert into public.projetos(id,nome,cliente_id,department_id)values(p,'TEST P',c,d);
 blocked:=false;
 begin insert into public.apontamentos(profile_id,projeto_id,cliente_id,horas_gastas)values(a,p,c2,1);exception when raise_exception then blocked:=true;end;
 if not blocked then raise exception 'FAIL client mismatch';end if;
 blocked:=false;
 begin insert into public.apontamentos(profile_id,projeto_id,modo,hora_inicio,hora_fim)values(a,p,'ponto',now(),now()-interval '1 hour');exception when raise_exception then blocked:=true;end;
 if not blocked then raise exception 'FAIL reversed dates';end if;
 insert into public.apontamentos(id,profile_id,projeto_id,modo,status,hora_inicio)values(e,a,p,'ponto','em_andamento',now()-interval '1 hour');
 blocked:=false;
 begin insert into public.apontamentos(profile_id,projeto_id,modo,status,hora_inicio)values(a,p,'ponto','em_andamento',now());exception when unique_violation then blocked:=true;end;
 if not blocked then raise exception 'FAIL duplicate active timer';end if;
 perform public.finalizar_apontamento(e);
 if not exists(select 1 from public.apontamentos where id=e and timer_seconds=extract(epoch from(hora_fim-hora_inicio)) and timer_seconds>=3600 and abs(horas_gastas-timer_seconds/3600)<0.00000001 and status='finalizado')then raise exception 'FAIL timer calculation';end if;
 update public.apontamentos set approval_status='enviado' where id=e;
 update public.apontamentos set approval_status='aprovado' where id=e;
 update public.apontamentos set approval_status='rascunho' where id=e;
 if not exists(select 1 from public.apontamentos where id=e and reviewed_by is null)then raise exception 'FAIL admin reopen';end if;
 blocked:=false;
 -- on delete restrict levanta restrict_violation (23001), não foreign_key_violation (23503)
 begin delete from public.projetos where id=p;exception when foreign_key_violation or restrict_violation then blocked:=true;end;
 if not blocked then raise exception 'FAIL history deleted';end if;
 reset role;
end $$;
rollback;
