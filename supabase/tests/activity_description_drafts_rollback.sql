-- Rascunhos de descrição: só o dono lê, só o dispositivo escreve.
begin;
do $test$
declare
 a uuid:=gen_random_uuid(); g uuid:=gen_random_uuid(); dev uuid:=gen_random_uuid();
 emp uuid:=gen_random_uuid(); dep uuid; cred uuid; seg text:=repeat('x',43);
 dia date:=(now() at time zone 'America/Sao_Paulo')::date; k text:='site:exemplo.invalid';
 r jsonb; n int; filho uuid; negado boolean; t0 timestamptz:=now()-interval '1 minute'; linha jsonb;
begin
 select id into dep from public.departments limit 1;
 insert into auth.users(id,raw_user_meta_data) values(a,'{"nome":"Dono"}'),(g,'{"nome":"Gestor"}');
 insert into public.empresas(id,nome,ativo,created_by) values(emp,'Empresa rascunho '||emp,true,a);
 update public.profiles set active=true,empresa_id=emp,department_id=dep where id in(a,g);
 update public.profiles set role='manager' where id=g;
 insert into public.capture_devices(profile_id,device_id) values(a,dev);
 insert into private.capture_device_credentials(profile_id,device_id,attempt_id,secret_hash,consent_version,activated_at)
 values(a,dev,gen_random_uuid(),encode(sha256(convert_to(seg,'UTF8')),'hex'),'native-v1',now()) returning id into cred;
 insert into public.activity_daily(profile_id,day,context_key,context_label,app,project_hint,detected_seconds,confirmed_seconds,first_seen_at,last_seen_at)
 values(a,dia,k,'Exemplo','Edge','A classificar',900,0,now(),now());
 linha:=jsonb_build_object('context_key',k,'title','T1','detail','D1','covered_from',null,'covered_until',t0,'active_seconds',600);

 set local role anon;
 r:=public.ingest_device_activity_descriptions(cred,'errado',dia,t0,jsonb_build_array(linha));
 if (r->>'ok')::boolean then raise exception 'FAIL segredo errado aceito'; end if;
 r:=public.ingest_device_activity_descriptions(cred,seg,dia,t0,jsonb_build_array(linha));
 if not (r->>'ok')::boolean or (r->'result'->>'saved')::int<>1 then raise exception 'FAIL rascunho não salvo %',r; end if;
 negado:=false;
 begin perform 1 from public.activity_description_drafts; exception when insufficient_privilege then negado:=true; end;
 if not negado then raise exception 'FAIL anon tem SELECT'; end if;
 negado:=false;
 begin perform public.my_activity_descriptions(dia); exception when insufficient_privilege then negado:=true; end;
 if not negado then raise exception 'FAIL anon executa leitura'; end if;
 reset role;

 perform set_config('request.jwt.claim.sub',a::text,true);
 set local role authenticated;
 if (select title from public.my_activity_descriptions(dia)) is distinct from 'T1' then raise exception 'FAIL dono não lê'; end if;
 negado:=false;
 begin
  insert into public.activity_description_drafts(profile_id,day,context_key,title,detail,covered_until,active_seconds,generated_at)
  values(a,dia,'x','x','x',now(),600,now());
 exception when insufficient_privilege then negado:=true; end;
 if not negado then raise exception 'FAIL escrita direta permitida'; end if;
 reset role;
 perform set_config('request.jwt.claim.sub',g::text,true);
 set local role authenticated;
 select count(*) into n from public.activity_description_drafts;
 if n<>0 then raise exception 'FAIL gestor lê tabela'; end if;
 select count(*) into n from public.my_activity_descriptions(dia);
 if n<>0 then raise exception 'FAIL gestor lê rascunho'; end if;
 reset role;

 perform public.ingest_device_activity_descriptions(cred,seg,dia,t0-interval '1 minute',jsonb_build_array(linha||'{"title":"VELHO"}'));
 if (select title from public.activity_description_drafts where profile_id=a)<>'T1' then raise exception 'FAIL lote antigo substituiu'; end if;
 perform public.ingest_device_activity_descriptions(cred,seg,dia,t0+interval '1 second','[]');
 if not exists(select 1 from public.activity_description_drafts where profile_id=a) then raise exception 'FAIL lote vazio apagou'; end if;
 negado:=false;
 begin perform public.ingest_device_activity_descriptions(cred,seg,dia-8,t0,jsonb_build_array(linha));
 exception when raise_exception then negado:=true; end;
 if not negado then raise exception 'FAIL dia fora da janela aceito'; end if;
 negado:=false;
 begin perform public.ingest_device_activity_descriptions(cred,seg,dia,t0+interval '2 seconds',jsonb_build_array(linha||jsonb_build_object('detail',repeat('x',2001))));
 exception when raise_exception then negado:=true; end;
 if not negado then raise exception 'FAIL descrição longa aceita'; end if;

 -- A ingestão do dia apaga e recria activity_daily; o rascunho fica.
 delete from public.activity_daily where profile_id=a;
 if not exists(select 1 from public.activity_description_drafts where profile_id=a) then raise exception 'FAIL rascunho sumiu com activity_daily'; end if;
 insert into public.activity_daily(profile_id,day,context_key,context_label,app,project_hint,detected_seconds,confirmed_seconds,first_seen_at,last_seen_at)
 values(a,dia,k,'Exemplo','Edge','A classificar',900,0,now(),now());

 -- Dividir só uma parte não apaga a descrição do restante.
 update public.activity_daily set detected_seconds=1800 where profile_id=a;
 perform set_config('request.jwt.claim.sub',a::text,true);
 set local role authenticated;
 perform public.split_pending_daily_activity(dia,dia,k,gen_random_uuid(),'Parte','P',900,null,null,null,null,null);
 select count(*) into n from public.my_activity_descriptions(dia);
 if n<>1 then raise exception 'FAIL divisão parcial apagou o rascunho do restante'; end if;
 reset role;

 -- Registrar esconde o rascunho anterior; só o tempo novo volta a ter um.
 perform set_config('request.jwt.claim.sub',a::text,true);
 set local role authenticated;
 filho:=(public.split_pending_daily_activity(dia,dia,k,gen_random_uuid(),'T1','D1',900,null,null,null,null,null)->>'child_entry_id')::uuid;
 select count(*) into n from public.my_activity_descriptions(dia);
 if n<>0 then raise exception 'FAIL rascunho anterior ao registro continua visível'; end if;
 reset role;
 r:=public.ingest_device_activity_descriptions(cred,seg,dia,t0+interval '3 seconds',jsonb_build_array(linha));
 if (r->'result'->'registered_until'->>k)::timestamptz is distinct from least(t0,now()) then
  raise exception 'FAIL corte não é o fim coberto pelo rascunho confirmado: % x %',r,t0; end if;
 if (r->'result'->>'saved')::int<>0 or r->'result'->'registered_until'->>k is null then raise exception 'FAIL aceitou rascunho sem corte: %',r; end if;
 r:=public.ingest_device_activity_descriptions(cred,seg,dia,t0+interval '4 seconds',
  jsonb_build_array(linha||jsonb_build_object('title','T2','covered_from',r->'result'->'registered_until'->>k)));
 if (r->'result'->>'saved')::int<>1 then raise exception 'FAIL rascunho novo recusado %',r; end if;
 set local role authenticated;
 if (select title from public.my_activity_descriptions(dia)) is distinct from 'T2' then raise exception 'FAIL tempo novo sem rascunho'; end if;

 -- Devolver o registro: o rascunho parcial some e o dia volta a ser coberto.
 perform public.devolver_registro_para_revisao(filho);
 select count(*) into n from public.my_activity_descriptions(dia);
 if n<>0 then raise exception 'FAIL devolver expôs rascunho que só cobre o fim do dia'; end if;
 reset role;
 r:=public.ingest_device_activity_descriptions(cred,seg,dia,t0+interval '5 seconds',jsonb_build_array(linha||'{"title":"T3"}'));
 if (r->'result'->>'saved')::int<>1 or r->'result'->'registered_until'?k then raise exception 'FAIL devolver não liberou o dia: %',r; end if;

 insert into public.activity_description_drafts(profile_id,day,context_key,title,detail,covered_until,active_seconds,generated_at)
 values(a,dia-31,'velho','v','v',now(),600,now()),(g,dia-31,'velho','v','v',now(),600,now());
 set local role authenticated;
 if exists(select 1 from public.activity_description_drafts where context_key='velho') then raise exception 'FAIL dono ainda lê rascunho vencido'; end if;
 reset role;
 perform public.ingest_device_activity_descriptions(cred,seg,dia,t0+interval '6 seconds','[]');
 if exists(select 1 from public.activity_description_drafts where context_key='velho') then raise exception 'FAIL rascunho de 31 dias não apagado'; end if;

 -- Relógio do PC adiantado não bloqueia.
 r:=public.ingest_device_activity_descriptions(cred,seg,dia,now()+interval '1 day','[]');
 if not (r->>'ok')::boolean then raise exception 'FAIL relógio adiantado bloqueou'; end if;
 set local role anon;
 negado:=false;
 begin perform 1 from private.activity_description_cuts; exception when insufficient_privilege then negado:=true; end;
 if not negado then raise exception 'FAIL anon lê cortes'; end if;
 reset role;

 update private.capture_device_credentials set revoked_at=now() where id=cred;
 r:=public.ingest_device_activity_descriptions(cred,seg,dia,t0+interval '7 seconds',jsonb_build_array(linha));
 if r->>'state'<>'revoked' then raise exception 'FAIL credencial revogada aceita'; end if;
end $test$;
rollback;
