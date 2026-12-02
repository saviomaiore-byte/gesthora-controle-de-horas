-- Run as postgres against a test database. All fixtures are rolled back.
begin;
do $test$
declare
 a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid();
 manager_id uuid:=gen_random_uuid(); admin_id uuid:=gen_random_uuid(); inactive_id uuid:=gen_random_uuid();
 dep uuid; p uuid:=gen_random_uuid(); p_with_client uuid:=gen_random_uuid(); removable uuid:=gen_random_uuid();
 client_id uuid:=gen_random_uuid(); entry_id uuid; client_entry uuid; official_id uuid; again_id uuid;
 device uuid:=gen_random_uuid(); n integer; denied boolean;
 day_ date:=(now() at time zone 'America/Sao_Paulo')::date;
 minute_ timestamptz:=date_trunc('minute',now());
 batch jsonb;
begin
 select id into dep from public.departments limit 1;
 insert into auth.users(id,raw_user_meta_data)
 values(a,'{"nome":"Fixture A"}'),(b,'{"nome":"Fixture B"}'),(manager_id,'{"nome":"Fixture Manager"}'),(admin_id,'{"nome":"Fixture Admin"}'),(inactive_id,'{"nome":"Fixture Inactive"}');
 update public.profiles set active=true,department_id=dep where id in(a,b,manager_id,admin_id);
 update public.profiles set role='manager' where id=manager_id;
 update public.profiles set role='admin' where id=admin_id;
 update public.profiles set active=false where id=inactive_id;
 perform set_config('request.jwt.claim.sub',a::text,true);
 set local role authenticated;

 -- The old schema/policy must fail this assertion, not silently skip the case.
 denied:=false;
 begin
  insert into public.projetos(id,nome) values(p,'PRIVATE OPTIONAL PROJECT');
 exception when not_null_violation or insufficient_privilege then denied:=true;
 end;
 if denied then raise exception 'FAIL active employee cannot create a project without optional fields'; end if;
 if not exists(select 1 from public.projetos where id=p and created_by=a
   and cliente_id is null and empresa_id is null and data_inicio is null and data_fim is null
   and status='pendente') then raise exception 'FAIL project defaults and optional fields'; end if;

 update public.projetos set status='em_andamento' where id=p;
 update public.projetos set status='concluido' where id=p;
 if not exists(select 1 from public.projetos where id=p and status='concluido') then
  raise exception 'FAIL valid statuses'; end if;
 if (select count(*) from public.project_status_events where projeto_id=p)<>2 then
  raise exception 'FAIL status transitions not audited exactly once'; end if;
 update public.projetos set archived_at=now() where id=p;
 if not exists(select 1 from public.project_status_events where projeto_id=p
    and estado_anterior='concluido' and estado_novo='concluido'
    and archived_at_anterior is null and archived_at_novo is not null and changed_by=a) then
  raise exception 'FAIL archive transition audit'; end if;
 update public.projetos set archived_at=null,status='em_andamento' where id=p;
 select count(*) into n from public.project_status_events where projeto_id=p;
 update public.projetos set nome='PRIVATE OPTIONAL PROJECT RENAMED' where id=p;
 if (select count(*) from public.project_status_events where projeto_id=p)<>n then
  raise exception 'FAIL unrelated update created an audit event'; end if;
 if not private.can_read_project(p) or not private.can_manage_project(p) then
  raise exception 'FAIL owner helpers'; end if;

 denied:=false;
 begin update public.projetos set status='pausado' where id=p;
 exception when check_violation then denied:=true; end;
 if not denied then raise exception 'FAIL paused status still accepted'; end if;
 denied:=false;
 begin update public.projetos set data_inicio='2026-10-05',data_fim='2026-10-04' where id=p;
 exception when check_violation then denied:=true; end;
 if not denied then raise exception 'FAIL reversed project dates'; end if;
 denied:=false;
 begin update public.projetos set nome=' ' where id=p;
 exception when check_violation then denied:=true; end;
 if not denied then raise exception 'FAIL blank project name'; end if;
 denied:=false;
 begin insert into public.projetos(nome,created_by) values('FORGED OWNER',b);
 exception when insufficient_privilege then denied:=true; end;
 if not denied then raise exception 'FAIL creating for another owner'; end if;
 denied:=false;
 begin update public.projetos set created_by=b where id=p;
 exception when insufficient_privilege or raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL owner transfer'; end if;

 -- Owners can delete unused projects; the legacy membership table is retained.
 insert into public.projetos(id,nome) values(removable,'UNUSED OWN PROJECT');
 delete from public.projetos where id=removable;
 get diagnostics n=row_count;
 if n<>1 then raise exception 'FAIL deleting an unused own project'; end if;

 insert into public.clientes(id,nome) values(client_id,'PRIVATE PROJECT CLIENT');
 insert into public.projetos(id,nome,cliente_id,status,department_id)
 values(p_with_client,'PRIVATE WITH CLIENT',client_id,'em_andamento',dep);
 insert into public.apontamentos(profile_id,projeto_id,descricao,horas_gastas,modo,status)
 values(a,p,'Clientless time entry',1,'manual','finalizado') returning id into entry_id;
 if not exists(select 1 from public.apontamentos where id=entry_id and cliente_id is null) then
  raise exception 'FAIL time entry in clientless project'; end if;
 update public.apontamentos set approval_status='enviado' where id=entry_id;
 insert into public.apontamentos(profile_id,projeto_id,descricao,horas_gastas,modo,status)
 values(a,p_with_client,'Time entry with inferred client',1,'manual','finalizado') returning id into client_entry;
 if not exists(select 1 from public.apontamentos where id=client_entry and cliente_id=client_id) then
  raise exception 'FAIL inferred project client'; end if;
 update public.apontamentos set approval_status='enviado' where id=client_entry;

 official_id:=public.create_manual_activity(day_,15,p,'Manual clientless activity');
 if not exists(select 1 from public.apontamentos where id=official_id and projeto_id=p
    and cliente_id is null and horas_gastas=0.25) then raise exception 'FAIL clientless manual RPC'; end if;
 official_id:=public.create_gap_activity(day_,5,p,'Clientless gap',repeat('a',64));
 again_id:=public.create_gap_activity(day_,5,p,'Clientless gap',repeat('a',64));
 if official_id<>again_id then raise exception 'FAIL clientless gap idempotency'; end if;

 batch:=jsonb_build_array(jsonb_build_object('minute_start',minute_,'active_seconds',20,
  'context_key','site:private-project.test','context_label','Project activity','project_hint','A classificar','app','Edge'));
 perform public.ingest_activity_day(device,day_,now(),batch);
 official_id:=public.confirm_daily_activity(day_,'site:private-project.test','Clientless daily',p);
 batch:=jsonb_set(batch,'{0,active_seconds}','30');
 perform public.ingest_activity_day(device,day_,now()+interval '1 second',batch);
 again_id:=public.confirm_daily_activity(day_,'site:private-project.test','Clientless daily',p);
 if official_id<>again_id or not exists(select 1 from public.apontamentos where id=official_id
    and projeto_id=p and cliente_id is null and abs(horas_gastas-30.0/3600)<0.00000001) then
  raise exception 'FAIL clientless daily confirmation/reuse'; end if;
 reset role;
 insert into public.activity_suggestions(profile_id,device_id,minute_start,active_seconds,
   project_hint,app,classification,context_key,context_label)
 values(a,device,minute_,5,'A classificar','Edge','a_classificar','site:legacy-private-project.test','Legacy project activity');
 set local role authenticated;
 official_id:=public.confirm_activity_suggestion(minute_,'site:legacy-private-project.test',p,'Legacy clientless activity');
 if not exists(select 1 from public.apontamentos where id=official_id and projeto_id=p
    and cliente_id is null and approval_status='enviado') then raise exception 'FAIL clientless legacy suggestion RPC'; end if;
 if not exists(select 1 from public.vw_horas_por_projeto where projeto_id=p and cliente_nome is null
    and total_horas>0) then raise exception 'FAIL report omits clientless project'; end if;

 -- Old membership/visibility flags cannot grant access.
 reset role;
 perform set_config('request.jwt.claim.sub',admin_id::text,true);
 update public.projetos set visivel_para_todos=true where id=p; -- admin-only legacy flag
 insert into public.project_members(projeto_id,profile_id) values(p,b);
 set local role authenticated;
 perform set_config('request.jwt.claim.sub',b::text,true);
 if exists(select 1 from public.projetos where id in(p,p_with_client)) then raise exception 'FAIL other employee reads project'; end if;
 if private.can_read_project(p) or private.can_manage_project(p) then raise exception 'FAIL membership/visibility grants access'; end if;
 update public.projetos set nome='INTRUSION' where id=p;
 get diagnostics n=row_count;
 if n<>0 then raise exception 'FAIL other employee updates project'; end if;
 delete from public.projetos where id=p;
 get diagnostics n=row_count;
 if n<>0 then raise exception 'FAIL other employee deletes project'; end if;
 if exists(select 1 from public.project_status_events where projeto_id=p) then raise exception 'FAIL foreign audit history exposed'; end if;
 if exists(select 1 from public.vw_horas_por_projeto where projeto_id=p) then raise exception 'FAIL report leaks project'; end if;
 denied:=false;
 begin insert into public.apontamentos(profile_id,projeto_id,descricao,horas_gastas)
 values(b,p,'Foreign project injection',1);
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL foreign project time injection'; end if;
 denied:=false;
 begin perform public.create_manual_activity(day_,1,p,'Foreign project RPC');
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL RPC bypasses private project'; end if;

 perform set_config('request.jwt.claim.sub',manager_id::text,true);
 if exists(select 1 from public.projetos where id in(p,p_with_client)) then raise exception 'FAIL manager reads foreign project'; end if;
 if private.can_read_project(p) or private.can_manage_project(p) then raise exception 'FAIL manager helper exception'; end if;
 if exists(select 1 from public.vw_horas_por_projeto where projeto_id in(p,p_with_client)) then raise exception 'FAIL manager report leaks metadata'; end if;
 -- Critical regression: reviewer must approve without SELECT permission on project.
 update public.apontamentos set approval_status='aprovado' where id in(entry_id,client_entry);
 get diagnostics n=row_count;
 if n<>2 then raise exception 'FAIL manager approval affected % records instead of 2',n; end if;
 if (select count(*) from public.apontamentos where id in(entry_id,client_entry)
    and approval_status='aprovado' and reviewed_by=manager_id)<>2 then raise exception 'FAIL reviewer approval state'; end if;

 perform set_config('request.jwt.claim.sub',admin_id::text,true);
 if exists(select 1 from public.projetos where id in(p,p_with_client)) then raise exception 'FAIL admin reads foreign project'; end if;
 if private.can_read_project(p) or private.can_manage_project(p) then raise exception 'FAIL admin helper exception'; end if;
 if exists(select 1 from public.vw_horas_por_projeto where projeto_id in(p,p_with_client)) then raise exception 'FAIL admin report leaks metadata'; end if;

 perform set_config('request.jwt.claim.sub',a::text,true);
 denied:=false;
 begin insert into public.project_status_events(projeto_id,estado_anterior,estado_novo)
 values(p,'pendente','concluido'); exception when insufficient_privilege then denied:=true; end;
 if not denied then raise exception 'FAIL client forges audit event'; end if;

 perform set_config('request.jwt.claim.sub',inactive_id::text,true);
 if exists(select 1 from public.projetos) or private.can_read_project(p) then raise exception 'FAIL inactive account access'; end if;
 denied:=false;
 begin insert into public.projetos(nome) values('INACTIVE PROJECT');
 exception when insufficient_privilege then denied:=true; end;
 if not denied then raise exception 'FAIL inactive account creates project'; end if;
 reset role;
 if exists(select 1 from public.projetos where status='pausado') then raise exception 'FAIL paused rows remain'; end if;
 raise notice 'PASS private projects: ownership, audit, optional client, RPCs and reviewer regression';
end
$test$;
rollback;
