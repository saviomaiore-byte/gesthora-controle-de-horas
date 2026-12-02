begin;
do $$
declare
 admin_id uuid:=gen_random_uuid(); manager_id uuid:=gen_random_uuid();
 empresa_test uuid:=gen_random_uuid();
 emp_a uuid:=gen_random_uuid(); emp_b uuid:=gen_random_uuid(); inactive_id uuid:=gen_random_uuid();
 d uuid; cliente uuid; tipo uuid;
 ev_a1 uuid; ev_a2 uuid; ev_a3 uuid; ev_a4 uuid; ev_other uuid; ev_b_tracked uuid;
 blocked boolean; n integer; soma numeric;
begin
 select id into d from public.departments order by name limit 1;
 insert into auth.users(id,raw_user_meta_data) values
  (admin_id,'{"nome":"Admin Painel"}'),(manager_id,'{"nome":"Manager Painel"}'),
  (emp_a,'{"nome":"Func A Painel"}'),(emp_b,'{"nome":"Func B Painel"}'),(inactive_id,'{"nome":"Inativo Painel"}');
 update public.profiles set active=true,department_id=d where id in(admin_id,manager_id,emp_a,emp_b);
 update public.profiles set role='admin' where id=admin_id;
 update public.profiles set role='manager' where id=manager_id;
 update public.profiles set active=false where id=inactive_id;
 insert into public.empresas(id,nome,ativo,created_by) values(empresa_test,'Empresa painel teste',true,manager_id);
 update public.profiles set empresa_id=empresa_test where id=manager_id;

 perform set_config('request.jwt.claim.sub',manager_id::text,true);
 set local role authenticated;
 cliente:=gen_random_uuid();
 insert into public.clientes(id,nome) values(cliente,'Cliente Painel');
 insert into public.tipos_obrigacao(id,nome) values(gen_random_uuid(),'Tipo Painel') returning id into tipo;

 -- ev_a1: responsável emp_a, atrasado 5 dias, sem apontamento
 insert into public.eventos(id,cliente_id,tipo_obrigacao_id,responsavel_id,status,vencimento)
  values(gen_random_uuid(),cliente,tipo,emp_a,'pendente',current_date-5) returning id into ev_a1;

 -- ev_a2: responsável emp_a, vence hoje, 2 apontamentos (1 finalizado 2h, 1 em_andamento sem horas)
 insert into public.eventos(id,cliente_id,tipo_obrigacao_id,responsavel_id,status,vencimento)
  values(gen_random_uuid(),cliente,tipo,emp_a,'em_execucao',current_date) returning id into ev_a2;

 -- ev_a3: responsável emp_a, vencido há 10 dias mas CONCLUÍDO — não deve contar como atrasado
 insert into public.eventos(id,cliente_id,tipo_obrigacao_id,responsavel_id,status,vencimento)
  values(gen_random_uuid(),cliente,tipo,emp_a,'concluido',current_date-10) returning id into ev_a3;

 -- ev_a4: responsável emp_a, sem vencimento — nunca atrasado nem vencendo hoje
 insert into public.eventos(id,cliente_id,tipo_obrigacao_id,responsavel_id,status,vencimento)
  values(gen_random_uuid(),cliente,tipo,emp_a,'pendente',null) returning id into ev_a4;

 -- ev_other: responsável manager_id, nem emp_a nem emp_b têm qualquer relação
 insert into public.eventos(id,cliente_id,tipo_obrigacao_id,responsavel_id,status,vencimento)
  values(gen_random_uuid(),cliente,tipo,manager_id,'pendente',current_date) returning id into ev_other;

 -- ev_b_tracked: responsável manager_id, mas emp_b lançou apontamento — emp_b deve ver, emp_a não
 insert into public.eventos(id,cliente_id,tipo_obrigacao_id,responsavel_id,status,vencimento)
  values(gen_random_uuid(),cliente,tipo,manager_id,'pendente',current_date+3) returning id into ev_b_tracked;
 reset role;

 -- emp_a lança os 2 apontamentos em ev_a2, como ele mesmo (profile_id deve ser o próprio autor)
 perform set_config('request.jwt.claim.sub',emp_a::text,true);
 set local role authenticated;
 insert into public.apontamentos(profile_id,evento_id,data,modo,status,tipo,horas_gastas)
  values(emp_a,ev_a2,current_date,'manual','finalizado','evento',2);
 insert into public.apontamentos(profile_id,evento_id,data,modo,status,tipo,hora_inicio)
  values(emp_a,ev_a2,current_date,'ponto','em_andamento','evento',now());
 reset role;

 -- emp_b lança o apontamento em ev_b_tracked, como ele mesmo — e também em ev_a2 (evento de emp_a),
 -- pra provar que a agregação de horas/contagem não fica restrita à RLS pessoal de apontamentos
 -- (emp_a não tem direito de revisão sobre emp_b, então não enxergaria a linha crua de emp_b)
 perform set_config('request.jwt.claim.sub',emp_b::text,true);
 set local role authenticated;
 insert into public.apontamentos(profile_id,evento_id,data,modo,status,tipo,horas_gastas)
  values(emp_b,ev_b_tracked,current_date,'manual','finalizado','evento',1);
 insert into public.apontamentos(profile_id,evento_id,data,modo,status,tipo,horas_gastas)
  values(emp_b,ev_a2,current_date,'manual','finalizado','evento',5);
 reset role;

 -- admin vê todos os 6 eventos
 perform set_config('request.jwt.claim.sub',admin_id::text,true);
 set local role authenticated;
 select count(*) into n from public.vw_painel_obrigacoes;
 if n<>6 then raise exception 'FAIL admin não vê todos os eventos (viu %)',n; end if;
 reset role;

 -- manager vê todos os 6 eventos
 perform set_config('request.jwt.claim.sub',manager_id::text,true);
 set local role authenticated;
 select count(*) into n from public.vw_painel_obrigacoes;
 if n<>6 then raise exception 'FAIL manager não vê todos os eventos (viu %)',n; end if;

 -- flags e agregados, conferidos pela sessão do manager (que vê tudo)
 if not exists(select 1 from public.vw_painel_obrigacoes where evento_id=ev_a1
    and atrasado and not vencendo_hoje and dias_atraso=5 and sem_apontamento and tracking_count=0) then
  raise exception 'FAIL flags/agregados de ev_a1 (atrasado sem apontamento)';
 end if;
 if not exists(select 1 from public.vw_painel_obrigacoes where evento_id=ev_a2
    and not atrasado and vencendo_hoje and dias_atraso=0 and not sem_apontamento
    and tracking_count=3) then
  raise exception 'FAIL flags/agregados de ev_a2 (vencendo hoje, 3 apontamentos incluindo o de emp_b)';
 end if;
 select total_horas into soma from public.vw_painel_obrigacoes where evento_id=ev_a2;
 if soma is distinct from 7 then raise exception 'FAIL total_horas de ev_a2 deveria ser 7 (2 de emp_a + 5 de emp_b, só finalizados), veio %',soma; end if;
 if not exists(select 1 from public.vw_painel_obrigacoes where evento_id=ev_a3
    and not atrasado and not vencendo_hoje and dias_atraso=0) then
  raise exception 'FAIL ev_a3 concluído e vencido não deveria contar como atrasado';
 end if;
 if not exists(select 1 from public.vw_painel_obrigacoes where evento_id=ev_a4
    and not atrasado and not vencendo_hoje and dias_atraso=0) then
  raise exception 'FAIL ev_a4 sem vencimento não deveria contar como atrasado/vencendo hoje';
 end if;
 reset role;

 -- emp_a vê só seus 4 eventos (ev_a1..ev_a4), não vê ev_other nem ev_b_tracked
 perform set_config('request.jwt.claim.sub',emp_a::text,true);
 set local role authenticated;
 select count(*) into n from public.vw_painel_obrigacoes;
 if n<>4 then raise exception 'FAIL emp_a deveria ver 4 eventos, viu %',n; end if;
 if exists(select 1 from public.vw_painel_obrigacoes where evento_id in(ev_other,ev_b_tracked)) then
  raise exception 'FAIL emp_a viu evento de outra pessoa sem relação';
 end if;
 -- crítico: a agregação de ev_a2 não pode ficar restrita à RLS pessoal de apontamentos — emp_a
 -- não tem direito de revisão sobre emp_b e não enxergaria a linha crua dele, mas o total de
 -- horas/apontamentos do evento deve refletir TODO mundo que apontou, não só quem o próprio
 -- usuário logado consegue ler diretamente.
 if not exists(select 1 from public.vw_painel_obrigacoes where evento_id=ev_a2
    and tracking_count=3) then
  raise exception 'FAIL agregação de ev_a2 na sessão de emp_a ficou restrita por RLS de apontamentos';
 end if;
 select total_horas into soma from public.vw_painel_obrigacoes where evento_id=ev_a2;
 if soma is distinct from 7 then
  raise exception 'FAIL total_horas de ev_a2 na sessão de emp_a deveria ser 7, veio %',soma;
 end if;
 reset role;

 -- emp_b vê ev_b_tracked (onde lançou apontamento) e também ev_a2 (onde também apontou, mesmo
 -- sem ser o responsável) — não vê os demais eventos de emp_a nem ev_other
 perform set_config('request.jwt.claim.sub',emp_b::text,true);
 set local role authenticated;
 select count(*) into n from public.vw_painel_obrigacoes;
 if n<>2 then raise exception 'FAIL emp_b deveria ver 2 eventos, viu %',n; end if;
 if not exists(select 1 from public.vw_painel_obrigacoes where evento_id=ev_b_tracked) then
  raise exception 'FAIL emp_b não viu o evento em que lançou apontamento';
 end if;
 if not exists(select 1 from public.vw_painel_obrigacoes where evento_id=ev_a2) then
  raise exception 'FAIL emp_b não viu ev_a2, onde também apontou horas';
 end if;
 if exists(select 1 from public.vw_painel_obrigacoes where evento_id in(ev_a1,ev_a3,ev_a4,ev_other)) then
  raise exception 'FAIL emp_b viu evento sem nenhuma relação';
 end if;
 reset role;

 -- usuário inativo não vê nada
 perform set_config('request.jwt.claim.sub',inactive_id::text,true);
 set local role authenticated;
 select count(*) into n from public.vw_painel_obrigacoes;
 if n<>0 then raise exception 'FAIL usuário inativo viu % eventos',n; end if;
 reset role;

 -- anônimo não lê nada
 set local role anon;
 blocked:=false;
 begin perform * from public.vw_painel_obrigacoes;exception when insufficient_privilege then blocked:=true;end;
 if not blocked then raise exception 'FAIL anon leu a view do painel'; end if;
 reset role;

 -- "hoje" tem que ser calculado no fuso de São Paulo (mesma convenção já usada em
 -- safe_monthly_closure/aggregate_activity_daily), não no fuso da sessão/servidor —
 -- current_date bruto erra vencendo_hoje/atrasado por horas todo dia perto da virada UTC.
 if (select pg_get_viewdef('public.vw_painel_obrigacoes'::regclass)) not like '%America/Sao_Paulo%' then
  raise exception 'FAIL view não usa o fuso horário America/Sao_Paulo para calcular "hoje"';
 end if;
end $$;
rollback;
