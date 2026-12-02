begin;
do $$
declare employee_id uuid:=gen_random_uuid(); admin_id uuid:=gen_random_uuid(); device uuid:=gen_random_uuid();
 client_id uuid:=gen_random_uuid(); project_id uuid:=gen_random_uuid(); dep_id uuid;
 sample_time timestamptz:=date_trunc('minute',now()); day_ date:=(now() at time zone 'America/Sao_Paulo')::date;
 batch jsonb; entry_id uuid; second_id uuid; blocked boolean:=false;
begin
 select id into dep_id from public.departments limit 1;
 insert into auth.users(id,raw_user_meta_data) values(employee_id,'{"nome":"SQL rollback fixture"}'),(admin_id,'{"nome":"SQL rollback fixture"}');
 update public.profiles set active=true,department_id=dep_id where id in(employee_id,admin_id);
 update public.profiles set role='admin' where id=admin_id;
 perform set_config('request.jwt.claim.sub',employee_id::text,true);
 set local role authenticated;
 insert into public.clientes(id,nome) values(client_id,'REVIEW TEST CLIENT');
 insert into public.projetos(id,nome,cliente_id,department_id,status) values(project_id,'REVIEW TEST PROJECT',client_id,dep_id,'em_andamento');
 insert into public.project_members(projeto_id,profile_id) values(project_id,employee_id);
 perform set_config('request.jwt.claim.sub',employee_id::text,true);
 batch:=jsonb_build_array(jsonb_build_object('minute_start',sample_time,'active_seconds',30,
  'context_key','site:example.test','context_label','Integração','project_hint','A classificar','app','Edge'));
 perform public.ingest_activity_day(device,day_,now(),batch);
 entry_id:=public.confirm_daily_activity(day_,'site:example.test','Integração',project_id);
 if not exists(select 1 from public.apontamentos where id=entry_id and profile_id=employee_id
  and projeto_id=project_id and descricao='Integração' and abs(horas_gastas-30.0/3600)<0.00000001
  and approval_status='aprovado' and status='finalizado') then raise exception 'FAIL official entry'; end if;
 if not exists(select 1 from public.activity_daily where profile_id=employee_id and day=day_
  and context_key='site:example.test' and confirmed_seconds=30 and apontamento_id=entry_id) then
  raise exception 'FAIL review state'; end if;
 batch:=jsonb_set(batch,'{0,active_seconds}','45');
 perform public.ingest_activity_day(device,day_,now()+interval '1 second',batch);
 second_id:=public.confirm_daily_activity(day_,'site:example.test','Integração',project_id);
 if second_id<>entry_id then raise exception 'FAIL reused entry id';end if;
 if (select count(*) from public.apontamentos where id=entry_id)<>1 then raise exception 'FAIL duplicate entry'; end if;
 if not exists(select 1 from public.apontamentos where id=entry_id and abs(horas_gastas-45.0/3600)<0.00000001) then raise exception 'FAIL updated total';end if;
 blocked:=false;
 begin perform public.confirm_daily_activity(day_,'site:example.test','Integração',project_id);
 exception when raise_exception then blocked:=true; end;
 if not blocked then raise exception 'FAIL confirmation without new time';end if;
end $$;
rollback;
