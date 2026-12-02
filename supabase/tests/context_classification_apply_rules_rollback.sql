-- Run as postgres against a test database. All fixtures are rolled back.
begin;
do $test$
declare
 a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid();
 e1 uuid:=gen_random_uuid(); c1 uuid:=gen_random_uuid(); c2 uuid:=gen_random_uuid();
 p1 uuid:=gen_random_uuid(); p_archived uuid:=gen_random_uuid(); p_b uuid:=gen_random_uuid();
 device uuid:=gen_random_uuid();
 day_ date:=(now() at time zone 'America/Sao_Paulo')::date-1;
 minute_ timestamptz:=(((now() at time zone 'America/Sao_Paulo')::date-1)+time '10:00') at time zone 'America/Sao_Paulo';
 batch jsonb; entry uuid; n integer;
begin
 insert into auth.users(id,raw_user_meta_data)
 values(a,'{"nome":"Fixture A"}'),(b,'{"nome":"Fixture B"}');
 update public.profiles set active=true where id in(a,b);
 perform set_config('request.jwt.claim.sub',a::text,true);
 set local role authenticated;

 insert into public.empresas(id,nome) values(e1,'RULE EMPRESA 1');
 insert into public.clientes(id,nome) values(c1,'RULE CLIENTE 1'),(c2,'RULE CLIENTE 2');
 insert into public.projetos(id,nome,cliente_id,empresa_id,status)
  values(p1,'RULE PROJETO 1',c1,e1,'em_andamento');
 insert into public.projetos(id,nome,cliente_id,empresa_id,status)
  values(p_archived,'RULE PROJETO ARQUIVADO',c1,e1,'em_andamento');

 reset role;
 perform set_config('request.jwt.claim.sub',b::text,true);
 set local role authenticated;
 insert into public.projetos(id,nome,status) values(p_b,'RULE PROJETO B','em_andamento');

 reset role;
 perform set_config('request.jwt.claim.sub',a::text,true);
 set local role authenticated;

 -- Regra de projeto: confirmar sem passar destino usa a regra, preenchendo
 -- cliente/empresa a partir do próprio projeto.
 perform public.upsert_context_rule('app:excel.exe:rule-project',p1,null,null);
 -- O upsert já preenche last_used_at. Zerar a fixture como postgres permite
 -- provar que foi a confirmação que marcou o uso, sem depender de now()
 -- mudar dentro da mesma transação (ele não muda).
 reset role;
 update public.activity_context_rules set last_used_at=null
   where profile_id=a and context_key='app:excel.exe:rule-project';
 set local role authenticated;
 batch:=jsonb_build_array(jsonb_build_object('minute_start',minute_,'active_seconds',30,
  'context_key','app:excel.exe:rule-project','context_label','Rule project','project_hint','A classificar','app','Excel'));
 perform public.ingest_activity_day(device,day_,now(),batch);
 entry:=public.confirm_daily_activity(day_,'app:excel.exe:rule-project','Trabalho via regra');
 if not exists(select 1 from public.apontamentos where id=entry
   and projeto_id=p1 and cliente_id=c1 and empresa_id=e1 and tipo='projeto') then
  raise exception 'FAIL rule-based project confirmation did not fill client/company'; end if;
 if not exists(select 1 from public.activity_context_rules
   where profile_id=a and context_key='app:excel.exe:rule-project' and last_used_at is not null) then
  raise exception 'FAIL rule last_used_at not stamped'; end if;

 -- Crescimento: reconfirmar sem destino (mesmo padrão do app) não pode achar
 -- que o destino mudou só porque veio null de novo.
 batch:=batch||jsonb_build_array(jsonb_build_object('minute_start',minute_+interval '1 minute','active_seconds',30,
  'context_key','app:excel.exe:rule-project','context_label','Rule project','project_hint','A classificar','app','Excel'));
 perform public.ingest_activity_day(device,day_,now()+interval '1 second',batch);
 if entry<>public.confirm_daily_activity(day_,'app:excel.exe:rule-project','Trabalho via regra') then
  raise exception 'FAIL growth reconfirmation after rule auto-fill created a new entry'; end if;
 if not exists(select 1 from public.apontamentos where id=entry and abs(horas_gastas-60.0/3600)<0.00000001) then
  raise exception 'FAIL growth reconfirmation did not update hours'; end if;

 -- Regra de cliente-só.
 perform public.upsert_context_rule('app:winword.exe:rule-client',null,c2,null);
 batch:=jsonb_build_array(jsonb_build_object('minute_start',minute_,'active_seconds',20,
  'context_key','app:winword.exe:rule-client','context_label','Rule client','project_hint','A classificar','app','Word'));
 perform public.ingest_activity_day(device,day_,now()+interval '2 seconds',batch);
 entry:=public.confirm_daily_activity(day_,'app:winword.exe:rule-client','Trabalho cliente via regra');
 if not exists(select 1 from public.apontamentos where id=entry
   and cliente_id=c2 and projeto_id is null and empresa_id is null and tipo='projeto') then
  raise exception 'FAIL rule-based client-only confirmation'; end if;

 -- Sem regra: comportamento permanece igual ao da Fase 2 (interno, sem destino).
 batch:=jsonb_build_array(jsonb_build_object('minute_start',minute_,'active_seconds',15,
  'context_key','site:no-rule.test','context_label','No rule','project_hint','A classificar','app','Edge'));
 perform public.ingest_activity_day(device,day_,now()+interval '3 seconds',batch);
 entry:=public.confirm_daily_activity(day_,'site:no-rule.test','Sem regra');
 if not exists(select 1 from public.apontamentos where id=entry
   and projeto_id is null and cliente_id is null and empresa_id is null and tipo='interno') then
  raise exception 'FAIL no-rule confirmation changed default behavior'; end if;

 -- Destino explícito ignora a regra existente para o mesmo context_key.
 perform public.upsert_context_rule('app:acrobat.exe:rule-override',null,c2,null);
 reset role;
 update public.activity_context_rules set last_used_at=null
   where profile_id=a and context_key='app:acrobat.exe:rule-override';
 set local role authenticated;
 batch:=jsonb_build_array(jsonb_build_object('minute_start',minute_,'active_seconds',10,
  'context_key','app:acrobat.exe:rule-override','context_label','Rule override','project_hint','A classificar','app','PDF'));
 perform public.ingest_activity_day(device,day_,now()+interval '4 seconds',batch);
 entry:=public.confirm_daily_activity(day_,'app:acrobat.exe:rule-override','Explícito',null,null,e1);
 if not exists(select 1 from public.apontamentos where id=entry
   and empresa_id=e1 and cliente_id is null and tipo='interno') then
  raise exception 'FAIL explicit destino did not override existing rule'; end if;
 if exists(select 1 from public.activity_context_rules
   where profile_id=a and context_key='app:acrobat.exe:rule-override' and last_used_at is not null) then
  raise exception 'FAIL rule last_used_at stamped when it was bypassed'; end if;

 -- Regra obsoleta (projeto arquivado): não bloqueia a confirmação, desativa
 -- a regra e cai para sem destino, deixando o tempo classificável manualmente.
 perform public.upsert_context_rule('app:powerpnt.exe:rule-stale',p_archived,null,null);
 -- A regra precisa ser salva enquanto o projeto ainda está disponível.
 update public.projetos set archived_at=now() where id=p_archived;
 batch:=jsonb_build_array(jsonb_build_object('minute_start',minute_,'active_seconds',12,
  'context_key','app:powerpnt.exe:rule-stale','context_label','Rule stale','project_hint','A classificar','app','PowerPoint'));
 perform public.ingest_activity_day(device,day_,now()+interval '5 seconds',batch);
 entry:=public.confirm_daily_activity(day_,'app:powerpnt.exe:rule-stale','Regra obsoleta');
 if not exists(select 1 from public.apontamentos where id=entry
   and projeto_id is null and cliente_id is null and empresa_id is null and tipo='interno') then
  raise exception 'FAIL stale rule blocked confirmation instead of falling back'; end if;
 if exists(select 1 from public.activity_context_rules
   where profile_id=a and context_key='app:powerpnt.exe:rule-stale' and ativo) then
  raise exception 'FAIL stale rule not deactivated'; end if;

 -- Isolamento entre contas: a regra de B nunca é considerada para A.
 reset role;
 perform set_config('request.jwt.claim.sub',b::text,true);
 set local role authenticated;
 perform public.upsert_context_rule('app:cursor.exe:shared-key',p_b,null,null);
 reset role;
 perform set_config('request.jwt.claim.sub',a::text,true);
 set local role authenticated;
 batch:=jsonb_build_array(jsonb_build_object('minute_start',minute_,'active_seconds',8,
  'context_key','app:cursor.exe:shared-key','context_label','Shared key','project_hint','A classificar','app','Cursor'));
 perform public.ingest_activity_day(device,day_,now()+interval '6 seconds',batch);
 entry:=public.confirm_daily_activity(day_,'app:cursor.exe:shared-key','Minha própria');
 if not exists(select 1 from public.apontamentos where id=entry
   and projeto_id is null and cliente_id is null and empresa_id is null) then
  raise exception 'FAIL other account rule with the same context_key leaked across accounts'; end if;

 reset role;
 raise notice 'PASS context classification Fase 3: confirm_daily_activity applies active personal rules';
end
$test$;
rollback;
