-- equipe_pendentes: gestor/admin vê os pendentes (V1 e V2, ainda sem
-- apontamento) de alguém da mesma empresa, igual Registros mostra pra ela
-- mesma — mas só leitura. Fora da empresa, ou sem papel de gestor/admin,
-- é bloqueado. Roda contra o banco vinculado dentro de uma transação
-- revertida; não grava nada.
begin;

do $$
declare
  empresa uuid:=gen_random_uuid();
  gestor uuid:=gen_random_uuid(); funcionario uuid:=gen_random_uuid(); estranho uuid:=gen_random_uuid();
  device uuid:=gen_random_uuid();
  r jsonb;
begin
  insert into auth.users(id,raw_user_meta_data) values(gestor,'{"nome":"Gestor"}');
  insert into public.empresas(id,nome,ativo,created_by) values(empresa,'Empresa teste equipe_pendentes',true,gestor);
  update public.profiles set active=true,role='manager',empresa_id=empresa where id=gestor;

  insert into auth.users(id,raw_user_meta_data) values(funcionario,'{"nome":"Funcionário"}');
  update public.profiles set active=true,role='employee',empresa_id=empresa where id=funcionario;

  insert into auth.users(id,raw_user_meta_data) values(estranho,'{"nome":"Outra empresa"}');
  insert into public.empresas(id,nome,ativo,created_by) values(gen_random_uuid(),'Outra empresa',true,estranho);
  update public.profiles set active=true,role='manager',empresa_id=(select id from public.empresas where created_by=estranho) where id=estranho;

  insert into public.capture_devices(profile_id,device_id) values(funcionario,device);
  insert into public.activity_daily(profile_id,day,context_key,context_label,app,project_hint,detected_seconds,confirmed_seconds,first_seen_at,last_seen_at)
  values(funcionario,current_date,'app:pendente-teste.exe','Teste pendente','Teste','A classificar',600,0,now()-interval '10 minutes',now());

  -- Gestor da mesma empresa vê o pendente.
  perform set_config('request.jwt.claim.sub',gestor::text,true);
  r:=public.equipe_pendentes(funcionario,current_date,current_date);
  if jsonb_array_length(r->'v1')<>1 then raise exception 'FAIL: gestor não viu o pendente V1 da pessoa'; end if;
  if (r->'v1'->0->>'context_key')<>'app:pendente-teste.exe' then raise exception 'FAIL: pendente errado retornado'; end if;

  -- Gestor de outra empresa é bloqueado.
  perform set_config('request.jwt.claim.sub',estranho::text,true);
  begin
   perform public.equipe_pendentes(funcionario,current_date,current_date);
   raise exception 'FAIL: gestor de outra empresa conseguiu acessar';
  exception when raise_exception then
   if sqlerrm='FAIL: gestor de outra empresa conseguiu acessar' then raise; end if;
  end;

  -- O próprio funcionário (sem papel de gestor/admin) não acessa via esta RPC.
  perform set_config('request.jwt.claim.sub',funcionario::text,true);
  begin
   perform public.equipe_pendentes(funcionario,current_date,current_date);
   raise exception 'FAIL: colaborador sem papel de gestor conseguiu acessar';
  exception when raise_exception then
   if sqlerrm='FAIL: colaborador sem papel de gestor conseguiu acessar' then raise; end if;
  end;

  create temp table resultado_teste as select true as passou;
end $$;

select passou,'PASS: equipe_pendentes mostra o pendente pro gestor certo e bloqueia os demais' as resultado from resultado_teste;

rollback;
