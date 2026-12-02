-- Run as postgres. Writes use authenticated; all fixtures are rolled back.
begin;
do $test$
declare
 u uuid:=gen_random_uuid(); device uuid:=gen_random_uuid(); p uuid:=gen_random_uuid();
 entry_id uuid; rejected boolean:=false; constraint_name_ text;
 day_ date:=(now() at time zone 'America/Sao_Paulo')::date-1;
 t timestamptz; batch jsonb;
begin
 if not exists(select 1 from information_schema.columns
   where table_schema='public' and table_name='apontamentos' and column_name='detalhe'
     and data_type='text' and is_nullable='YES' and column_default is null) then
   raise exception 'FAIL detalhe must be nullable text without default'; end if;
 insert into auth.users(id,raw_user_meta_data) values(u,'{"nome":"Detalhe rollback fixture"}');
 update public.profiles set active=true where id=u;
 perform set_config('request.jwt.claim.sub',u::text,true);
 set local role authenticated;

 insert into public.apontamentos(profile_id,descricao,detalhe,horas_gastas,modo,status,tipo)
 values(u,'Título curto','Descrição longa do trabalho',0.5,'manual','finalizado','interno') returning id into entry_id;
 if not exists(select 1 from public.apontamentos where id=entry_id
   and descricao='Título curto' and detalhe='Descrição longa do trabalho') then
   raise exception 'FAIL title and long description not stored independently'; end if;

 insert into public.apontamentos(profile_id,descricao,horas_gastas,modo,status,tipo)
 values(u,'Sem detalhe',0.5,'manual','finalizado','interno') returning id into entry_id;
 if not exists(select 1 from public.apontamentos where id=entry_id and detalhe is null) then
   raise exception 'FAIL omitted detalhe not NULL'; end if;

 insert into public.apontamentos(profile_id,descricao,detalhe,horas_gastas,modo,status,tipo)
 values(u,'Limite válido',repeat('á',2000),0.5,'manual','finalizado','interno') returning id into entry_id;
 if not exists(select 1 from public.apontamentos where id=entry_id and length(detalhe)=2000) then
   raise exception 'FAIL 2000 characters refused'; end if;
 begin
   insert into public.apontamentos(profile_id,descricao,detalhe,horas_gastas,modo,status,tipo)
   values(u,'Acima do limite',repeat('á',2001),0.5,'manual','finalizado','interno');
 exception when check_violation then
   get stacked diagnostics constraint_name_=constraint_name;
   if constraint_name_<>'apontamento_detalhe_tamanho' then raise; end if;
   rejected:=true;
 end;
 if not rejected then raise exception 'FAIL 2001 characters accepted'; end if;

 -- V1 keeps collecting without the field; confirmation creates the official entry.
 t:=(day_+time '10:00') at time zone 'America/Sao_Paulo';
 batch:=jsonb_build_array(jsonb_build_object('minute_start',t,'active_seconds',30,
   'context_key','app:detail-test.exe','context_label','Captura detalhe','app','Editor','project_hint','A classificar'));
 perform public.ingest_activity_day(device,day_,now(),batch);
 entry_id:=public.confirm_daily_activity(day_,'app:detail-test.exe','Título da captura');
 if not exists(select 1 from public.apontamentos where id=entry_id and detalhe is null
   and descricao='Título da captura' and abs(horas_gastas-30.0/3600)<0.00000001) then
   raise exception 'FAIL V1 capture confirmation with NULL detalhe'; end if;

 -- V2 creates the project entry directly on a different day, without mixing sources.
 insert into public.projetos(id,nome,status) values(p,'Detalhe capture project','em_andamento');
 t:=t-interval '1 day';
 batch:=jsonb_build_array(jsonb_build_object('segment_id',gen_random_uuid(),'start_at',t,
   'end_at',t+interval '30 seconds','active_seconds',30,'context_key','app:detail-test.exe',
   'context_label','Captura projeto','project_id',p));
 perform public.ingest_activity_segments_v2(device,now(),batch);
 if not exists(select 1 from public.project_activity_buckets b join public.apontamentos a on a.id=b.apontamento_id
   where b.profile_id=u and b.projeto_id=p and a.detalhe is null
     and abs(a.horas_gastas-30.0/3600)<0.00000001) then
   raise exception 'FAIL V2 automatic project entry with NULL detalhe'; end if;
 reset role;
 raise notice 'PASS apontamento detalhe: independent title, optional field, length boundary and V1/V2 capture';
end $test$;
rollback;
