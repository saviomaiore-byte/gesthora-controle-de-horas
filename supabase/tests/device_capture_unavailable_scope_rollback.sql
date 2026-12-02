-- Um escopo encerrado não pode bloquear a captura inteira do dia.
begin;
do $test$
declare
 owner_id uuid:=gen_random_uuid(); other_id uuid:=gen_random_uuid();
 active_project uuid:=gen_random_uuid(); closed_project uuid:=gen_random_uuid();
 foreign_project uuid:=gen_random_uuid(); sample_at timestamptz;
 original jsonb; normalized jsonb; rejected boolean:=false;
begin
 insert into auth.users(id,raw_user_meta_data) values
  (owner_id,'{"nome":"Capture owner"}'),(other_id,'{"nome":"Other owner"}');
 update public.profiles set active=true where id in (owner_id,other_id);
 perform set_config('request.jwt.claim.sub',owner_id::text,true);
 set local role authenticated;
 insert into public.projetos(id,nome,status) values
  (active_project,'Active scope','em_andamento'),
  (closed_project,'Closed scope','em_andamento');
 reset role;
 update public.projetos set status='concluido' where id=closed_project;
 perform set_config('request.jwt.claim.sub',other_id::text,true);
 set local role authenticated;
 insert into public.projetos(id,nome,status) values(foreign_project,'Foreign scope','em_andamento');
 reset role;
 sample_at:=clock_timestamp()+interval '1 second';
 original:=jsonb_build_array(
  jsonb_build_object('segment_id',gen_random_uuid(),'project_id',active_project,
   'scope_session_id',gen_random_uuid(),'start_at',sample_at,'end_at',sample_at+interval '1 second'),
  jsonb_build_object('segment_id',gen_random_uuid(),'project_id',closed_project,
   'scope_session_id',gen_random_uuid(),'client_id',gen_random_uuid(),
   'start_at',sample_at,'end_at',sample_at+interval '1 second'));
 normalized:=private.normalize_device_capture_scopes(owner_id,original);
 if normalized->0->>'project_id' is distinct from active_project::text
  or normalized->0->>'scope_session_id' is null then
  raise exception 'FAIL active project scope was changed'; end if;
 if normalized->1 ? 'project_id' or normalized->1 ? 'scope_session_id'
  or normalized->1 ? 'client_id' or normalized->1->>'segment_id' is distinct from original->1->>'segment_id' then
  raise exception 'FAIL closed scope did not retain its segment as unscoped evidence'; end if;
 begin
  perform private.normalize_device_capture_scopes(owner_id,jsonb_build_array(
   jsonb_build_object('project_id',foreign_project,'start_at',sample_at,
    'end_at',sample_at+interval '1 second')));
 exception when raise_exception then rejected:=true;
 end;
 if not rejected then raise exception 'FAIL another user project was accepted'; end if;
 raise notice 'PASS active scope preserved, closed scope demoted, foreign project rejected';
end;
$test$;
rollback;
