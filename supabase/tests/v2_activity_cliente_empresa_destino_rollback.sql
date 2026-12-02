begin;
do $test$
declare
 uid uuid:=gen_random_uuid(); device uuid:=gen_random_uuid();
 test_cliente_id uuid:=gen_random_uuid(); test_empresa_id uuid:=gen_random_uuid();
 bucket_a uuid:=gen_random_uuid(); bucket_b uuid:=gen_random_uuid(); bucket_c uuid:=gen_random_uuid(); bucket_d uuid:=gen_random_uuid();
 segment_a uuid:=gen_random_uuid(); segment_b uuid:=gen_random_uuid(); segment_c uuid:=gen_random_uuid(); segment_d uuid:=gen_random_uuid();
 entry_a uuid; entry_b uuid; entry_c uuid; entry_d uuid;
 d date:=(now() at time zone 'America/Sao_Paulo')::date-1;
 started timestamptz:=(((now() at time zone 'America/Sao_Paulo')::date-1)+time '09:00') at time zone 'America/Sao_Paulo';
 blocked boolean; remaining numeric;
begin
 insert into auth.users(id,raw_user_meta_data) values(uid,'{"nome":"V2 destino cliente/empresa"}');
 update public.profiles set active=true where id=uid;
 perform set_config('request.jwt.claim.sub',uid::text,true);
 insert into public.clientes(id,nome,created_by) values(test_cliente_id,'Cliente V2 destino teste',uid);
 insert into public.empresas(id,nome,ativo) values(test_empresa_id,'Empresa V2 destino teste',true);
 insert into public.capture_devices(profile_id,device_id) values(uid,device);

 -- Bucket A: 10 minutos contínuos, vai ser confirmado inteiro pra um cliente.
 insert into public.activity_capture_segments(profile_id,device_id,segment_id,raw_start_at,raw_end_at,
  raw_active_seconds,raw_active_intervals,accounted_intervals,accounted_seconds,
  context_key,context_label,projeto_id,evidence_captured_at)
 values(uid,device,segment_a,started,started+interval '10 minutes',600,
  tstzmultirange(tstzrange(started,started+interval '10 minutes','[)')),
  tstzmultirange(tstzrange(started,started+interval '10 minutes','[)')),600,
  'app:v2-destino-a.exe','V2 destino A',null,started+interval '10 minutes');
 insert into public.project_activity_buckets(id,profile_id,device_id,day,context_key,review_label,accounted_seconds)
 values(bucket_a,uid,device,d,'app:v2-destino-a.exe','V2 destino A',600);

 -- Bucket B: um segmento com DOIS pedaços ativos (simula uma pausa no meio),
 -- 5min + 5min = 10min, pra testar divisão cruzando o pedaço.
 insert into public.activity_capture_segments(profile_id,device_id,segment_id,raw_start_at,raw_end_at,
  raw_active_seconds,raw_active_intervals,accounted_intervals,accounted_seconds,
  context_key,context_label,projeto_id,evidence_captured_at)
 values(uid,device,segment_b,started,started+interval '20 minutes',600,
  tstzmultirange(tstzrange(started,started+interval '5 minutes','[)'))+tstzmultirange(tstzrange(started+interval '15 minutes',started+interval '20 minutes','[)')),
  tstzmultirange(tstzrange(started,started+interval '5 minutes','[)'))+tstzmultirange(tstzrange(started+interval '15 minutes',started+interval '20 minutes','[)')),600,
  'app:v2-destino-b.exe','V2 destino B',null,started+interval '20 minutes');
 insert into public.project_activity_buckets(id,profile_id,device_id,day,context_key,review_label,accounted_seconds)
 values(bucket_b,uid,device,d,'app:v2-destino-b.exe','V2 destino B',600);

 -- Bucket C: 10 minutos, vai ser confirmado inteiro pra uma empresa.
 insert into public.activity_capture_segments(profile_id,device_id,segment_id,raw_start_at,raw_end_at,
  raw_active_seconds,raw_active_intervals,accounted_intervals,accounted_seconds,
  context_key,context_label,projeto_id,evidence_captured_at)
 values(uid,device,segment_c,started,started+interval '10 minutes',600,
  tstzmultirange(tstzrange(started,started+interval '10 minutes','[)')),
  tstzmultirange(tstzrange(started,started+interval '10 minutes','[)')),600,
  'app:v2-destino-c.exe','V2 destino C',null,started+interval '10 minutes');
 insert into public.project_activity_buckets(id,profile_id,device_id,day,context_key,review_label,accounted_seconds)
 values(bucket_c,uid,device,d,'app:v2-destino-c.exe','V2 destino C',600);

 -- Bucket D: 10 minutos, vai ser confirmado pra cliente E empresa ao mesmo
 -- tempo (os dois destinos não são mais exclusivos).
 insert into public.activity_capture_segments(profile_id,device_id,segment_id,raw_start_at,raw_end_at,
  raw_active_seconds,raw_active_intervals,accounted_intervals,accounted_seconds,
  context_key,context_label,projeto_id,evidence_captured_at)
 values(uid,device,segment_d,started,started+interval '10 minutes',600,
  tstzmultirange(tstzrange(started,started+interval '10 minutes','[)')),
  tstzmultirange(tstzrange(started,started+interval '10 minutes','[)')),600,
  'app:v2-destino-d.exe','V2 destino D',null,started+interval '10 minutes');
 insert into public.project_activity_buckets(id,profile_id,device_id,day,context_key,review_label,accounted_seconds)
 values(bucket_d,uid,device,d,'app:v2-destino-d.exe','V2 destino D',600);

 set local role authenticated;

 -- 1) Confirmar o bucket A inteiro direto pra um cliente (sem projeto). O
 -- horário do apontamento vem do intervalo realmente capturado do segmento.
 entry_a:=public.confirm_v2_project_activity(bucket_a,null,'V2 destino A',p_cliente_id=>test_cliente_id);
 if not exists(select 1 from public.apontamentos where id=entry_a and profile_id=uid
  and projeto_id is null and cliente_id=test_cliente_id and empresa_id is null and tipo='projeto'
  and descricao='V2 destino A' and approval_status='aprovado' and abs(horas_gastas-600.0/3600)<0.00000001
  and hora_inicio=started and hora_fim=started+interval '10 minutes') then
  raise exception 'FAIL confirmar V2 direto pra cliente não criou o apontamento esperado, ou o horário não bateu';
 end if;

 -- 2) Confirmar o bucket C inteiro direto pra uma empresa (sem projeto).
 entry_c:=public.confirm_v2_project_activity(bucket_c,null,'V2 destino C',p_empresa_id=>test_empresa_id);
 if not exists(select 1 from public.apontamentos where id=entry_c and profile_id=uid
  and projeto_id is null and cliente_id is null and empresa_id=test_empresa_id and tipo='interno'
  and descricao='V2 destino C' and approval_status='aprovado' and abs(horas_gastas-600.0/3600)<0.00000001) then
  raise exception 'FAIL confirmar V2 direto pra empresa não criou o apontamento esperado';
 end if;

 -- 3) Não deixar escolher nenhum destino continua bloqueado.
 blocked:=false;
 begin perform public.confirm_v2_project_activity(bucket_b,null,'x');
 exception when others then blocked:=true; end;
 if not blocked then raise exception 'FAIL confirmar V2 sem nenhum destino foi aceito'; end if;

 -- 3b) Cliente E empresa juntos agora é aceito (destinos combináveis, igual
 -- ao registro manual) — os dois ficam salvos no mesmo apontamento.
 entry_d:=public.confirm_v2_project_activity(bucket_d,null,'V2 destino D',test_cliente_id,test_empresa_id);
 if not exists(select 1 from public.apontamentos where id=entry_d and profile_id=uid
  and projeto_id is null and cliente_id=test_cliente_id and empresa_id=test_empresa_id and tipo='projeto'
  and descricao='V2 destino D' and approval_status='aprovado' and abs(horas_gastas-600.0/3600)<0.00000001) then
  raise exception 'FAIL confirmar V2 com cliente e empresa juntos não salvou os dois destinos';
 end if;

 -- 4) Acesso: cliente/empresa inexistente tem que recusar.
 blocked:=false;
 begin perform public.confirm_v2_project_activity(bucket_b,null,'x',gen_random_uuid());
 exception when others then blocked:=true; end;
 if not blocked then raise exception 'FAIL confirmar V2 pra cliente inexistente foi aceito'; end if;

 -- 5) Dividir o bucket B: separar 7 minutos (atravessa os dois pedaços ativos
 -- do segmento — 5min inteiros + 2min cortados do segundo pedaço) pra um
 -- cliente, deixando 3 minutos pendentes.
 entry_b:=public.split_v2_pending_activity(bucket_b,420,'V2 destino B (parte)',p_cliente_id=>test_cliente_id);
 if not exists(select 1 from public.apontamentos where id=entry_b and profile_id=uid
  and projeto_id is null and cliente_id=test_cliente_id and empresa_id is null
  and descricao='V2 destino B (parte)' and approval_status='aprovado'
  and abs(horas_gastas-420.0/3600)<0.00000001) then
  raise exception 'FAIL dividir V2 pra cliente não criou o apontamento esperado';
 end if;
 select accounted_seconds into remaining from public.project_activity_buckets
  where profile_id=uid and device_id=device and day=d and context_key='app:v2-destino-b.exe'
   and projeto_id is null and review_cliente_id is null and review_empresa_id is null;
 if remaining is distinct from 180 then
  raise exception 'FAIL o restante pendente depois da divisão deveria ser 180s, ficou %',remaining;
 end if;

 -- 6) Dividir mais do que o disponível tem que recusar (bucket_b ainda tem
 -- 180s pendentes depois do passo 5; pedir 1000 excede isso).
 blocked:=false;
 begin perform public.split_v2_pending_activity(bucket_b,1000,'x',p_cliente_id=>test_cliente_id);
 exception when others then blocked:=true; end;
 if not blocked then raise exception 'FAIL dividir mais que o tempo pendente disponível foi aceito'; end if;

 reset role;
end;
$test$;
rollback;
