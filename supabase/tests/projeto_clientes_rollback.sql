-- supabase/tests/projeto_clientes_rollback.sql
-- Run as postgres against a test database. All fixtures are rolled back.
begin;
do $test$
declare
 a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid();
 empresa_test uuid:=gen_random_uuid();
 p uuid; p2 uuid; p_legado uuid; c1 uuid:=gen_random_uuid(); c2 uuid:=gen_random_uuid(); denied boolean;
begin
 insert into auth.users(id,raw_user_meta_data) values(a,'{"nome":"Fixture A"}'),(b,'{"nome":"Fixture B"}');
 update public.profiles set active=true where id in(a,b);
 insert into public.empresas(id,nome,ativo,created_by) values(empresa_test,'Empresa projeto teste',true,a);
 perform set_config('request.jwt.claim.sub',a::text,true);
 set local role authenticated;

 insert into public.projetos(nome,status) values('PREVIDENCIARIO','em_andamento') returning id into p;
 -- Sem "returning" aqui: a política de leitura de clientes reconsulta a
 -- própria tabela (private.can_read_client), e o recheck de RLS do
 -- RETURNING de um INSERT não enxerga a linha que ele mesmo acabou de
 -- criar nesse caso — por isso todo teste existente já insere clientes
 -- com id pré-gerado, como aqui.
 insert into public.clientes(id,nome) values(c1,'Cliente X');
 insert into public.clientes(id,nome) values(c2,'Cliente Y');

 -- Dono do projeto e do cliente consegue vincular.
 insert into public.projeto_clientes(projeto_id,cliente_id) values(p,c1);
 insert into public.projeto_clientes(projeto_id,cliente_id) values(p,c2);
 if (select count(*) from public.projeto_clientes where projeto_id=p)<>2 then
  raise exception 'FAIL dois clientes vinculados ao mesmo projeto'; end if;

 -- O mesmo cliente pode estar em outro projeto também (N:N). p2 fica assim
 -- até o fim do teste — é o projeto usado para provar, na Task 4/5, que as
 -- horas de c1 em p e em p2 não se misturam.
 insert into public.projetos(nome,status) values('DEPARTAMENTO PESSOAL','em_andamento') returning id into p2;
 insert into public.projeto_clientes(projeto_id,cliente_id) values(p2,c1);
 if (select count(*) from public.projeto_clientes where cliente_id=c1)<>2 then
  raise exception 'FAIL cliente vinculado a dois projetos'; end if;

 -- Projeto à parte para os testes de exclusividade com o campo legado
 -- (não compartilha cliente com p/p2, para não interferir no cenário acima).
 insert into public.projetos(nome,status) values('PROJETO COM CLIENTE LEGADO','em_andamento') returning id into p_legado;
 update public.projetos set cliente_id=c1 where id=p_legado;
 denied:=false;
 begin
  insert into public.projeto_clientes(projeto_id,cliente_id) values(p_legado,c2);
 exception when raise_exception then denied:=true;
 end;
 if not denied then raise exception 'FAIL projeto com cliente legado aceitou vínculo N:N'; end if;

 -- Exclusividade no outro sentido: projeto com vínculos N:N não aceita campo legado.
 denied:=false;
 begin
  update public.projetos set cliente_id=c1 where id=p;
 exception when raise_exception then denied:=true;
 end;
 if not denied then raise exception 'FAIL projeto com vínculos N:N aceitou cliente legado'; end if;

 -- Outro usuário não enxerga nem consegue vincular.
 perform set_config('request.jwt.claim.sub',b::text,true);
 if exists(select 1 from public.projeto_clientes where projeto_id=p) then
  raise exception 'FAIL outro usuário lê vínculos alheios'; end if;
 denied:=false;
 begin
  insert into public.projeto_clientes(projeto_id,cliente_id) values(p,c1);
 exception when insufficient_privilege or raise_exception then denied:=true;
 end;
 if not denied then raise exception 'FAIL outro usuário vincula cliente a projeto alheio'; end if;

 -- Sessão de escopo só aceita cliente vinculado ao mesmo projeto (defesa direta na tabela).
 perform set_config('request.jwt.claim.sub',a::text,true);
 set local role authenticated;
 declare
  device uuid:=gen_random_uuid(); sess uuid:=gen_random_uuid();
 begin
  insert into public.capture_devices(profile_id,device_id) values(a,device);
  -- project_capture_scope_sessions só tem "grant select" para authenticated
  -- (migração 20261005185152): toda escrita de produção passa pela função
  -- security definer ingest_activity_segments_v2. Para exercitar o trigger
  -- de validação diretamente, voltamos ao papel de conexão (postgres), que
  -- não depende do grant; o BEFORE trigger continua disparando normalmente.
  reset role;
  denied:=false;
  begin
   insert into public.project_capture_scope_sessions(id,profile_id,device_id,projeto_id,cliente_id,first_seen_at,last_seen_at)
   values(sess,a,device,p_legado,c2,now(),now());
  exception when raise_exception then denied:=true;
  end;
  if not denied then raise exception 'FAIL sessão de escopo aceitou cliente fora de projeto_clientes'; end if;
  insert into public.project_capture_scope_sessions(id,profile_id,device_id,projeto_id,cliente_id,first_seen_at,last_seen_at)
  values(sess,a,device,p,c1,now(),now());
  if not exists(select 1 from public.project_capture_scope_sessions where id=sess and cliente_id=c1) then
   raise exception 'FAIL sessão de escopo com cliente válido não foi gravada'; end if;
 end;

 -- Ingestão com client_id fora de projeto_clientes é rejeitada.
 -- capture_devices.profile_id é a chave primária (um computador por usuário,
 -- "Piloto limitado a um computador por usuário"), então reaproveita-se aqui
 -- o mesmo dispositivo já registrado para "a" no bloco de sessão de escopo
 -- acima; inserir um device_id novo para o mesmo profile_id violaria
 -- capture_devices_pkey.
 declare
  device2 uuid; seg_rej uuid:=gen_random_uuid(); batch jsonb; captura timestamptz:=now();
  rawstart timestamptz:=(date_trunc('day',now() at time zone 'America/Sao_Paulo')-interval '1 day') at time zone 'America/Sao_Paulo' + interval '9 hours';
 begin
  select device_id into device2 from public.capture_devices where profile_id=a;
  batch:=jsonb_build_array(jsonb_build_object('segment_id',seg_rej,
   'start_at',rawstart,'end_at',rawstart+interval '60 seconds','active_seconds',60,
   'context_key','app:questor.exe','context_label','Questor','project_id',p_legado,
   'scope_session_id',gen_random_uuid(),'client_id',c2));
  denied:=false;
  begin perform public.ingest_activity_segments_v2(device2,captura,batch);
  exception when raise_exception then denied:=true; end;
  if not denied then raise exception 'FAIL ingestão aceitou cliente não vinculado ao projeto'; end if;
 end;

 -- Usuário B não consegue usar o projeto/cliente de A mesmo citando os UUIDs certos.
 perform set_config('request.jwt.claim.sub',b::text,true);
 set local role authenticated;
 declare
  deviceb uuid:=gen_random_uuid(); segb uuid:=gen_random_uuid(); batch jsonb; captura timestamptz:=now();
  rawstart timestamptz:=(date_trunc('day',now() at time zone 'America/Sao_Paulo')-interval '1 day') at time zone 'America/Sao_Paulo' + interval '9 hours';
 begin
  insert into public.capture_devices(profile_id,device_id) values(b,deviceb);
  batch:=jsonb_build_array(jsonb_build_object('segment_id',segb,
   'start_at',rawstart,'end_at',rawstart+interval '60 seconds','active_seconds',60,
   'context_key','app:questor.exe','context_label','Questor','project_id',p,
   'scope_session_id',gen_random_uuid(),'client_id',c1));
  denied:=false;
  begin perform public.ingest_activity_segments_v2(deviceb,captura,batch);
  exception when raise_exception then denied:=true; end;
  if not denied then raise exception 'FAIL usuário B ingeriu usando projeto/cliente de A'; end if;
 end;

 -- Usuário A ingere para dois clientes do mesmo projeto, em trechos distintos.
 perform set_config('request.jwt.claim.sub',a::text,true);
 set local role authenticated;
 declare
  -- Mesmo motivo do bloco anterior: reaproveita o único dispositivo de "a"
  -- em vez de inserir um segundo device_id para o mesmo profile_id.
  device3 uuid; sx uuid:=gen_random_uuid(); sy uuid:=gen_random_uuid();
  seg1 uuid:=gen_random_uuid(); seg2 uuid:=gen_random_uuid(); batch jsonb; captura timestamptz:=now();
  rawstart timestamptz:=(date_trunc('day',now() at time zone 'America/Sao_Paulo')-interval '1 day') at time zone 'America/Sao_Paulo' + interval '9 hours';
 begin
  select device_id into device3 from public.capture_devices where profile_id=a;
  batch:=jsonb_build_array(
   jsonb_build_object('segment_id',seg1,'start_at',rawstart,'end_at',rawstart+interval '600 seconds',
    'active_seconds',600,'context_key','app:questor.exe','context_label','Questor - Cliente X',
    'project_id',p,'scope_session_id',sx,'client_id',c1),
   jsonb_build_object('segment_id',seg2,'start_at',rawstart+interval '600 seconds','end_at',rawstart+interval '1500 seconds',
    'active_seconds',900,'context_key','app:questor.exe','context_label','Questor - Cliente Y',
    'project_id',p,'scope_session_id',sy,'client_id',c2));
  perform public.ingest_activity_segments_v2(device3,captura,batch);
  if not exists(select 1 from public.activity_capture_segments where segment_id=seg1 and cliente_id=c1)
     or not exists(select 1 from public.activity_capture_segments where segment_id=seg2 and cliente_id=c2) then
   raise exception 'FAIL segmentos não gravaram o cliente de cada trecho'; end if;
 end;

 -- Fechamento diário: dois apontamentos distintos, um por cliente, sem misturar horas.
 declare
  dia date:=(now() at time zone 'America/Sao_Paulo')::date-1;
  ap1 record; ap2 record;
 begin
  select * into strict ap1 from public.apontamentos where profile_id=a and projeto_id=p and cliente_id=c1
   and capture_bucket_id is not null and data=dia;
  select * into strict ap2 from public.apontamentos where profile_id=a and projeto_id=p and cliente_id=c2
   and capture_bucket_id is not null and data=dia;
  if ap1.id is null or ap2.id is null then raise exception 'FAIL fechamento não gerou um apontamento por cliente'; end if;
  if ap1.id=ap2.id then raise exception 'FAIL os dois clientes caíram no mesmo apontamento'; end if;
  if abs(ap1.horas_gastas-600.0/3600)>0.00000001 then raise exception 'FAIL horas do cliente X incorretas: %',ap1.horas_gastas; end if;
  if abs(ap2.horas_gastas-900.0/3600)>0.00000001 then raise exception 'FAIL horas do cliente Y incorretas: %',ap2.horas_gastas; end if;
 end;

 -- Projeto sem cliente vinculado (p_legado com cliente legado c1) continua sem regressão:
 -- hora geral do projeto usa o campo legado, sem exigir vínculo N:N.
 -- Nota: capture_devices.profile_id é chave primária (um computador por
 -- usuário), então reaproveita-se aqui o único dispositivo já registrado
 -- para "a" em vez de inserir um device_id novo, que violaria a PK.
 -- Coletas sucessivas usam versões +1s/+2s; os segmentos ficam no dia
 -- anterior para o teste não depender do horário de execução.
 declare
  device4 uuid; seg3 uuid:=gen_random_uuid(); batch jsonb; captura timestamptz:=now()+interval '1 second';
  rawstart timestamptz:=(date_trunc('day',now() at time zone 'America/Sao_Paulo')-interval '1 day') at time zone 'America/Sao_Paulo' + interval '7 hours';
  dia date:=(now() at time zone 'America/Sao_Paulo')::date-1;
  ap3 record;
 begin
  select device_id into device4 from public.capture_devices where profile_id=a;
  batch:=jsonb_build_array(jsonb_build_object('segment_id',seg3,
   'start_at',rawstart,'end_at',rawstart+interval '300 seconds','active_seconds',300,
   'context_key','app:questor.exe','context_label','Questor geral','project_id',p_legado,
   'scope_session_id',gen_random_uuid()));
  perform public.ingest_activity_segments_v2(device4,captura,batch);
  select * into strict ap3 from public.apontamentos where profile_id=a and projeto_id=p_legado and data=dia
   and capture_bucket_id is not null;
  if ap3.id is null or ap3.cliente_id is distinct from c1 then
   raise exception 'FAIL projeto com cliente legado não derivou cliente_id sem vínculo N:N'; end if;
  -- Mudança posterior no cadastro legado não reclassifica o histórico.
  update public.projetos set cliente_id=c2 where id=p_legado;
 end;

 -- Mesmo cliente (c1) vinculado a dois projetos (p e p2): as horas de cada
 -- projeto para esse cliente precisam ficar em apontamentos separados, sem
 -- que o fechamento de um projeto contamine o total do outro.
 -- Mesma observação acima: reaproveita o único device_id de "a" e avança
 -- mais 1 segundo a captura (now() continua fixo na transação; a chamada
 -- anterior já usou now()+1s para este mesmo dispositivo).
 declare
  device5 uuid; seg4 uuid:=gen_random_uuid(); batch jsonb; captura timestamptz:=now()+interval '2 seconds';
  rawstart timestamptz:=(date_trunc('day',now() at time zone 'America/Sao_Paulo')-interval '1 day') at time zone 'America/Sao_Paulo' + interval '5 hours';
  dia date:=(now() at time zone 'America/Sao_Paulo')::date-1;
  ap_p record; ap_p2 record;
 begin
  select device_id into device5 from public.capture_devices where profile_id=a;
  batch:=jsonb_build_array(jsonb_build_object('segment_id',seg4,
   'start_at',rawstart,'end_at',rawstart+interval '420 seconds','active_seconds',420,
   'context_key','app:questor.exe','context_label','Questor - Cliente X no Depto Pessoal',
   'project_id',p2,'scope_session_id',gen_random_uuid(),'client_id',c1));
  perform public.ingest_activity_segments_v2(device5,captura,batch);
  select * into strict ap_p from public.apontamentos where profile_id=a and projeto_id=p and cliente_id=c1
   and capture_bucket_id is not null and data=dia;
  select * into strict ap_p2 from public.apontamentos where profile_id=a and projeto_id=p2 and cliente_id=c1
   and capture_bucket_id is not null and data=dia;
  if ap_p.id is null or ap_p2.id is null then raise exception 'FAIL fechamento não gerou apontamento de c1 em p2'; end if;
  if ap_p.id=ap_p2.id then raise exception 'FAIL o mesmo cliente em dois projetos caiu no mesmo apontamento'; end if;
  if abs(ap_p.horas_gastas-600.0/3600)>0.00000001 then
   raise exception 'FAIL horas de c1 em p mudaram depois de lançar horas de c1 em p2: %',ap_p.horas_gastas; end if;
  if abs(ap_p2.horas_gastas-420.0/3600)>0.00000001 then
   raise exception 'FAIL horas de c1 em p2 incorretas: %',ap_p2.horas_gastas; end if;
  if not exists(select 1 from public.apontamentos where projeto_id=p_legado
    and capture_bucket_id is not null and cliente_id=c1 and data=dia
    and abs(horas_gastas-300.0/3600)<0.00000001) then
   raise exception 'FAIL reconciliação reclassificou histórico do cliente legado'; end if;
 end;

 -- Relatório por pasta: totaliza por projeto e cliente, sem incluir o
 -- projeto legado que não usa vínculo N:N.
 perform set_config('request.jwt.claim.sub',a::text,true);
 set local role authenticated;

 if not exists(
   select 1
   from public.vw_horas_por_cliente_em_projeto
   where projeto_id=p
     and cliente_id=c1
     and abs(total_horas-600.0/3600)<0.00000001
 ) then
  raise exception 'FAIL view não traz o total correto do cliente X';
 end if;

 if not exists(
   select 1
   from public.vw_horas_por_cliente_em_projeto
   where projeto_id=p
     and cliente_id=c2
     and abs(total_horas-900.0/3600)<0.00000001
 ) then
  raise exception 'FAIL view não traz o total correto do cliente Y';
 end if;

 if exists(
   select 1
   from public.vw_horas_por_cliente_em_projeto
   where projeto_id=p_legado
 ) then
  raise exception 'FAIL view incluiu projeto legado sem vínculo N:N';
 end if;

 -- O mesmo cliente em dois projetos produz duas linhas independentes.
 if not exists(
   select 1
   from public.vw_horas_por_cliente_em_projeto
   where projeto_id=p2
     and cliente_id=c1
     and abs(total_horas-420.0/3600)<0.00000001
 ) then
  raise exception 'FAIL view não traz o total correto de c1 em p2';
 end if;

 if (
   select total_horas
   from public.vw_horas_por_cliente_em_projeto
   where projeto_id=p and cliente_id=c1
 ) = (
   select total_horas
   from public.vw_horas_por_cliente_em_projeto
   where projeto_id=p2 and cliente_id=c1
 ) then
  raise exception 'FAIL totais de c1 em p e p2 foram cruzados';
 end if;

 perform set_config('request.jwt.claim.sub',b::text,true);

 if exists(
   select 1
   from public.vw_horas_por_cliente_em_projeto
   where projeto_id=p
 ) then
  raise exception 'FAIL outro usuário lê a view de projeto alheio';
 end if;

 -- Reclassificação autorizada de um apontamento automático: o titular pode
 -- reatribuir o cliente de um lançamento de bucket com UPDATE direto — a
 -- mesma exceção que checar_acesso_apontamento já concede à reclassificação
 -- de destino (hora_inicio/hora_fim/horas_gastas/empresa_id/cliente_id/tipo/
 -- projeto_id), a mesma que alterar_destino_apontamento usa por baixo (ela
 -- não consegue expressar "mesmo projeto, outro cliente" porque
 -- resolve_activity_destination exige um destino único e mutuamente
 -- exclusivo entre projeto/cliente/empresa, um modelo anterior a este
 -- recurso de múltiplos clientes por projeto). Este cenário roda só agora,
 -- depois de todas as verificações acima que dependem do estado original
 -- de ap1 (cliente X, 600s): a reclassificação e a sincronização a seguir
 -- alteram esse apontamento de forma permanente dentro desta transação de
 -- teste (sempre desfeita pelo "rollback" final do arquivo).
 perform set_config('request.jwt.claim.sub',a::text,true);
 set local role authenticated;
 declare
  dia date:=(now() at time zone 'America/Sao_Paulo')::date-1;
  rawstart timestamptz:=(date_trunc('day',now() at time zone 'America/Sao_Paulo')-interval '1 day') at time zone 'America/Sao_Paulo' + interval '9 hours';
  ap1 record; device6 uuid; seg5 uuid:=gen_random_uuid(); batch jsonb;
  captura timestamptz:=now()+interval '3 seconds'; n integer;
 begin
  select * into strict ap1 from public.apontamentos where profile_id=a and projeto_id=p and cliente_id=c1
   and capture_bucket_id is not null and data=dia;

  update public.apontamentos set cliente_id=c2 where id=ap1.id;
  select * into strict ap1 from public.apontamentos where id=ap1.id;
  if ap1.cliente_id is distinct from c2 then
   raise exception 'FAIL reclassificação autorizada não mudou o cliente'; end if;

  -- Uma nova sincronização do mesmo bucket (mais atividade no mesmo
  -- contexto/cliente/projeto/dia) preserva o cliente reclassificado e só
  -- atualiza as horas — reconcile_activity_segments nunca lê nem reescreve
  -- cliente_id de um apontamento que já existe, da mesma forma que nunca
  -- mexe em hora_inicio/hora_fim depois de um ajuste manual de horário. O
  -- client_id enviado na ingestão é o do BUCKET (c1), não o do apontamento
  -- recém-reclassificado (c2) — é essa divergência deliberada que o teste
  -- verifica.
  select device_id into device6 from public.capture_devices where profile_id=a;
  batch:=jsonb_build_array(jsonb_build_object('segment_id',seg5,
   'start_at',rawstart+interval '1500 seconds','end_at',rawstart+interval '1560 seconds',
   'active_seconds',60,'context_key','app:questor.exe','context_label','Questor - Cliente X',
   'project_id',p,'scope_session_id',gen_random_uuid(),'client_id',c1));
  perform public.ingest_activity_segments_v2(device6,captura,batch);
  select * into strict ap1 from public.apontamentos where id=ap1.id;
  if ap1.cliente_id is distinct from c2 then
   raise exception 'FAIL nova sincronização reverteu a reclassificação do cliente'; end if;
  if abs(ap1.horas_gastas-660.0/3600)>0.00000001 then
   raise exception 'FAIL nova sincronização não atualizou as horas: %',ap1.horas_gastas; end if;

  -- Usuário sem acesso ao apontamento não consegue alterá-lo.
  perform set_config('request.jwt.claim.sub',b::text,true);
  update public.apontamentos set cliente_id=c1 where id=ap1.id;
  get diagnostics n=row_count;
  if n<>0 then raise exception 'FAIL usuário sem acesso alterou apontamento alheio'; end if;
  perform set_config('request.jwt.claim.sub',a::text,true);
 end;

 -- Revisão final (Fix 2): remover o vínculo projeto_clientes depois que um
 -- segmento já foi aceito não pode travar o resync daquele dia — o histórico
 -- é imutável (design doc, "Casos de borda": "a exclusão do vínculo não
 -- apaga apontamentos/activity_capture_segments já gravados... só impede
 -- abrir aquela pasta de novo"). Fica por último porque remove em definitivo
 -- o vínculo (p,c1) que os blocos acima pressupõem existir.
 set local role authenticated;
 declare
  device7 uuid; seg6 uuid:=gen_random_uuid(); scope6 uuid:=gen_random_uuid(); batch jsonb;
  captura1 timestamptz:=now()+interval '4 seconds'; captura2 timestamptz:=now()+interval '5 seconds';
  rawstart timestamptz:=(date_trunc('day',now() at time zone 'America/Sao_Paulo')-interval '1 day') at time zone 'America/Sao_Paulo' + interval '10 hours';
 begin
  select device_id into device7 from public.capture_devices where profile_id=a;
  batch:=jsonb_build_array(jsonb_build_object('segment_id',seg6,
   'start_at',rawstart,'end_at',rawstart+interval '60 seconds','active_seconds',60,
   'context_key','app:questor.exe','context_label','Questor - Cliente X resync',
   'project_id',p,'scope_session_id',scope6,'client_id',c1));
  perform public.ingest_activity_segments_v2(device7,captura1,batch);
  if not exists(select 1 from public.activity_capture_segments where segment_id=seg6 and cliente_id=c1) then
   raise exception 'FAIL ingestão inicial do cenário de desvínculo não gravou o cliente'; end if;

  delete from public.projeto_clientes where projeto_id=p and cliente_id=c1;

  -- Resync do mesmo segment_id, só com p_captured_at mais recente e nada
  -- mais mudado: tem que ser aceito, porque este segmento já foi aceito
  -- antes com esta identidade exata (segment_id/profile/device/projeto/
  -- cliente/scope_session) — não é um segmento novo sendo validado contra
  -- o vínculo atual, que acabou de ser removido.
  perform public.ingest_activity_segments_v2(device7,captura2,batch);
  if not exists(select 1 from public.activity_capture_segments where segment_id=seg6 and cliente_id=c1) then
   raise exception 'FAIL resync após remover o vínculo apagou/alterou o cliente do histórico'; end if;
 end;

 reset role;
 raise notice 'PASS projeto_clientes: vínculo N:N, exclusividade, colunas de captura, ingestão e fechamento por cliente, mesmo cliente em dois projetos, resync após remover vínculo não trava histórico já aceito';
end
$test$;
rollback;
