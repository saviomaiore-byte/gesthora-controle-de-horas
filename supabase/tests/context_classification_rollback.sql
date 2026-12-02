-- Run as postgres against a test database. All fixtures are rolled back.
begin;
do $test$
declare
 a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid();
 e1 uuid:=gen_random_uuid(); e2 uuid:=gen_random_uuid(); e_b uuid:=gen_random_uuid();
 c1 uuid:=gen_random_uuid(); c2 uuid:=gen_random_uuid(); c_b uuid:=gen_random_uuid();
 p1 uuid:=gen_random_uuid(); p_b uuid:=gen_random_uuid();
 device uuid:=gen_random_uuid();
 day_ date:=(now() at time zone 'America/Sao_Paulo')::date-1;
 minute_ timestamptz:=(((now() at time zone 'America/Sao_Paulo')::date-1)+time '10:00') at time zone 'America/Sao_Paulo';
 batch jsonb; rule_id uuid; denied boolean; n integer;
 entry1 uuid; entry2 uuid; alloc_ids uuid[]; alloc_a uuid; alloc_b uuid;
begin
 insert into auth.users(id,raw_user_meta_data)
 values(a,'{"nome":"Fixture A"}'),(b,'{"nome":"Fixture B"}');
 update public.profiles set active=true where id in(a,b);
 perform set_config('request.jwt.claim.sub',a::text,true);
 set local role authenticated;

 insert into public.empresas(id,nome) values(e1,'CTX EMPRESA 1'),(e2,'CTX EMPRESA 2');
 insert into public.clientes(id,nome) values(c1,'CTX CLIENTE 1'),(c2,'CTX CLIENTE 2');
 insert into public.projetos(id,nome,cliente_id,empresa_id,status)
  values(p1,'CTX PROJETO 1',c1,e1,'em_andamento');

 reset role;
 perform set_config('request.jwt.claim.sub',b::text,true);
 set local role authenticated;
 insert into public.empresas(id,nome) values(e_b,'CTX EMPRESA B');
 insert into public.clientes(id,nome) values(c_b,'CTX CLIENTE B');
 insert into public.projetos(id,nome,cliente_id,empresa_id,status)
  values(p_b,'CTX PROJETO B',c_b,e_b,'em_andamento');

 reset role;
 perform set_config('request.jwt.claim.sub',a::text,true);
 set local role authenticated;

 -- Regras pessoais: projeto preenche cliente/empresa; cliente e empresa ficam
 -- independentes entre si (não há vínculo cliente->empresa neste produto).
 rule_id:=public.upsert_context_rule('app:excel.exe:ctx-project',p1,null,null);
 if not exists(select 1 from public.activity_context_rules where id=rule_id
   and profile_id=a and cliente_id=c1 and empresa_id=e1 and tipo='projeto' and ativo) then
  raise exception 'FAIL project rule fills client and company'; end if;

 rule_id:=public.upsert_context_rule('app:winword.exe:ctx-client',null,c2,null);
 if not exists(select 1 from public.activity_context_rules where id=rule_id
   and cliente_id=c2 and empresa_id is null and tipo='projeto') then
  raise exception 'FAIL client-only rule'; end if;

 rule_id:=public.upsert_context_rule('app:powerpnt.exe:ctx-company',null,null,e2);
 if not exists(select 1 from public.activity_context_rules where id=rule_id
   and cliente_id is null and empresa_id=e2 and tipo='interno') then
  raise exception 'FAIL company-only rule'; end if;

 denied:=false;
 begin perform public.upsert_context_rule('app:ctx-foreign',p_b,null,null);
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL rule on foreign project accepted'; end if;

 denied:=false;
 begin perform public.upsert_context_rule('app:ctx-both',p1,c2,null);
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL rule with two destinations accepted'; end if;

 perform public.deactivate_context_rule('app:powerpnt.exe:ctx-company');
 if exists(select 1 from public.activity_context_rules
   where profile_id=a and context_key='app:powerpnt.exe:ctx-company' and ativo) then
  raise exception 'FAIL deactivated rule still active'; end if;

 reset role;
 perform set_config('request.jwt.claim.sub',b::text,true);
 set local role authenticated;
 if exists(select 1 from public.activity_context_rules where profile_id=a) then
  raise exception 'FAIL other user reads rules'; end if;

 reset role;
 perform set_config('request.jwt.claim.sub',a::text,true);
 set local role authenticated;

 -- confirm_daily_activity agora aceita cliente-só e empresa-só, não só projeto.
 batch:=jsonb_build_array(jsonb_build_object('minute_start',minute_,'active_seconds',30,
  'context_key','site:ctx-client.test','context_label','Client activity','project_hint','A classificar','app','Edge'));
 perform public.ingest_activity_day(device,day_,now(),batch);
 entry1:=public.confirm_daily_activity(day_,'site:ctx-client.test','Trabalho do cliente',null,c2,null);
 if not exists(select 1 from public.apontamentos where id=entry1
   and cliente_id=c2 and projeto_id is null and empresa_id is null and tipo='projeto') then
  raise exception 'FAIL client-only confirmation'; end if;

 batch:=jsonb_build_array(jsonb_build_object('minute_start',minute_,'active_seconds',30,
  'context_key','site:ctx-company.test','context_label','Internal activity','project_hint','A classificar','app','Edge'));
 perform public.ingest_activity_day(device,day_,now()+interval '1 second',batch);
 entry2:=public.confirm_daily_activity(day_,'site:ctx-company.test','Trabalho interno',null,null,e2);
 if not exists(select 1 from public.apontamentos where id=entry2
   and empresa_id=e2 and cliente_id is null and projeto_id is null and tipo='interno') then
  raise exception 'FAIL company-only confirmation'; end if;

 denied:=false;
 begin perform public.confirm_daily_activity(day_,'site:ctx-company.test','x',null,null,e_b);
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL confirmation to foreign company accepted'; end if;

 denied:=false;
 begin perform public.confirm_daily_activity(day_,'site:ctx-client.test','x',p1,c2,null);
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL confirmation with two destinations accepted'; end if;

 -- Alocações: divide um contexto diário entre destinos distintos sem exceder
 -- detected_seconds, e devolve o saldo ao excluir uma alocação.
 batch:=jsonb_build_array(jsonb_build_object('minute_start',minute_,'active_seconds',60,
  'context_key','app:excel.exe:ctx-split','context_label','Split activity','project_hint','A classificar','app','Excel'));
 perform public.ingest_activity_day(device,day_,now()+interval '2 seconds',batch);
 batch:=batch||jsonb_build_array(jsonb_build_object('minute_start',minute_+interval '1 minute','active_seconds',60,
  'context_key','app:excel.exe:ctx-split','context_label','Split activity','project_hint','A classificar','app','Excel'));
 perform public.ingest_activity_day(device,day_,now()+interval '3 seconds',batch);

 denied:=false;
 begin perform public.allocate_context_time(day_,'app:excel.exe:ctx-split',
   jsonb_build_array(jsonb_build_object('seconds',150,'descricao','Demais','cliente_id',c2)));
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL allocation exceeding pending accepted'; end if;

 alloc_ids:=public.allocate_context_time(day_,'app:excel.exe:ctx-split',jsonb_build_array(
  jsonb_build_object('seconds',50,'descricao','Parte cliente','cliente_id',c2),
  jsonb_build_object('seconds',40,'descricao','Parte empresa','empresa_id',e2)));
 if array_length(alloc_ids,1)<>2 then raise exception 'FAIL allocate_context_time returned % ids',array_length(alloc_ids,1); end if;
 alloc_a:=alloc_ids[1]; alloc_b:=alloc_ids[2];
 if not exists(select 1 from public.activity_daily where profile_id=a and day=day_
   and context_key='app:excel.exe:ctx-split' and confirmed_seconds=90) then
  raise exception 'FAIL confirmed_seconds after partial allocation'; end if;
 if (select count(*) from public.activity_allocations where profile_id=a and day=day_
   and context_key='app:excel.exe:ctx-split')<>2 then raise exception 'FAIL allocation rows count'; end if;

 perform public.allocate_context_time(day_,'app:excel.exe:ctx-split',
  jsonb_build_array(jsonb_build_object('seconds',30,'descricao','Resto interno')));
 if not exists(select 1 from public.activity_daily where profile_id=a and day=day_
   and context_key='app:excel.exe:ctx-split' and confirmed_seconds=120) then
  raise exception 'FAIL confirmed_seconds after filling all pending time'; end if;

 perform public.delete_activity_allocation(alloc_a);
 if exists(select 1 from public.activity_allocations where id=alloc_a) then
  raise exception 'FAIL allocation still present after delete'; end if;
 if exists(select 1 from public.apontamentos where cliente_id=c2 and descricao='Parte cliente') then
  raise exception 'FAIL apontamento still present after allocation delete'; end if;
 if not exists(select 1 from public.activity_daily where profile_id=a and day=day_
   and context_key='app:excel.exe:ctx-split' and confirmed_seconds=70) then
  raise exception 'FAIL pending seconds not returned after delete'; end if;

 denied:=false;
 begin perform public.confirm_daily_activity(day_,'app:excel.exe:ctx-split','x',null,c2,null);
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL single-entry confirm accepted on a split context'; end if;

 denied:=false;
 begin perform public.allocate_context_time(day_,'site:ctx-client.test',
   jsonb_build_array(jsonb_build_object('seconds',1,'descricao','x','cliente_id',c2)));
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL split accepted on a single-entry context'; end if;

 -- Same explicit destination can be reconfirmed as capture grows.
 batch:=jsonb_build_array(jsonb_build_object('minute_start',minute_,'active_seconds',60,
  'context_key','site:ctx-client.test','context_label','Client activity','project_hint','A classificar','app','Edge'));
 perform public.ingest_activity_day(device,day_,now()+interval '4 seconds',batch);
 if public.confirm_daily_activity(day_,'site:ctx-client.test','Trabalho do cliente',null,c2,null) is distinct from entry1
  then raise exception 'FAIL same client reconfirmation changed official ID'; end if;
 if not exists(select 1 from public.apontamentos where id=entry1 and abs(horas_gastas-60.0/3600)<0.00000001)
  then raise exception 'FAIL client reconfirmation did not grow duration'; end if;
 denied:=false;
 begin perform public.allocate_context_time(day_,'app:excel.exe:ctx-split',
  jsonb_build_array(jsonb_build_object('seconds',0.0004,'descricao','Sub-millisecond')));
 exception when raise_exception or check_violation then denied:=true; end;
 if not denied then raise exception 'FAIL sub-millisecond allocation accepted'; end if;
 reset role; update public.profiles set role='admin' where id=a; set local role authenticated;
 denied:=false;
 begin update public.apontamentos set approval_status='rascunho'
  where id=(select apontamento_id from public.activity_allocations where id=alloc_b);
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL allocation source can be reopened'; end if;
 if has_function_privilege('anon','public.confirm_daily_activity(date,text,text,uuid,uuid,uuid)','EXECUTE')
  or has_function_privilege('anon','public.allocate_context_time(date,text,jsonb)','EXECUTE') then
  raise exception 'FAIL anonymous classification RPC permission'; end if;

 reset role;
 perform set_config('request.jwt.claim.sub',b::text,true);
 set local role authenticated;
 if exists(select 1 from public.activity_allocations where profile_id=a) then
  raise exception 'FAIL other user reads allocations'; end if;
 denied:=false;
 begin perform public.delete_activity_allocation(alloc_b);
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL other user deletes foreign allocation'; end if;

 reset role;
 raise notice 'PASS context classification: personal rules, client/company-only confirmation, split allocations';
end
$test$;
rollback;
