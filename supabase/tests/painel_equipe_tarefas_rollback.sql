begin;
do $test$
declare
 emp1 uuid:=gen_random_uuid(); emp2 uuid:=gen_random_uuid();
 gestor uuid:=gen_random_uuid(); func uuid:=gen_random_uuid(); colega uuid:=gen_random_uuid(); fora uuid:=gen_random_uuid();
 t uuid; ap uuid; n integer; logado numeric; denied boolean; r record; perfil public.profiles;
begin
 insert into auth.users(id,raw_user_meta_data) values
  (gestor,'{"nome":"Gestor A"}'),(func,'{"nome":"Func A"}'),(colega,'{"nome":"Colega A"}'),(fora,'{"nome":"Gestor B"}');
 insert into public.empresas(id,nome,created_by) values(emp1,'Empresa Teste A',gestor),(emp2,'Empresa Teste B',fora);
 update public.profiles set active=true,empresa_id=emp1 where id in(gestor,func,colega);
 update public.profiles set role='manager' where id=gestor;
 update public.profiles set active=true,empresa_id=emp2,role='manager' where id=fora;

 -- Funcionário comum não cria tarefa.
 perform set_config('request.jwt.claim.sub',func::text,true); set local role authenticated;
 denied:=false;
 begin insert into public.tarefas(profile_id,titulo,estimado_min,data_inicio,prazo) values(colega,'X',60,current_date,current_date);
 exception when insufficient_privilege then denied:=true; end;
 if not denied then raise exception 'FAIL funcionário criou tarefa'; end if;
 denied:=false;
 begin perform public.equipe_resumo(); exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL funcionário viu o painel'; end if;

 -- Gestor da empresa cria tarefa para o funcionário.
 reset role; perform set_config('request.jwt.claim.sub',gestor::text,true); set local role authenticated;
 insert into public.tarefas(profile_id,titulo,descricao,estimado_min,data_inicio,prazo)
 values(func,'Fechamento ECF','Revisar blocos',240,current_date,current_date+2) returning id into t;
 insert into public.tarefa_anexos(tarefa_id,storage_key,nome,mime,tamanho) values(t,t::text||'/checklist.pdf','checklist.pdf','application/pdf',1000);
 select count(*) into n from public.equipe_resumo();
 if n<>3 then raise exception 'FAIL painel deveria ter 3 pessoas da empresa A, tem %',n; end if;

 -- Gestor de outra empresa não vê nem gerencia.
 reset role; perform set_config('request.jwt.claim.sub',fora::text,true); set local role authenticated;
 select count(*) into n from public.tarefas where id=t;
 if n<>0 then raise exception 'FAIL gestor de outra empresa viu a tarefa'; end if;
 select count(*) into n from public.equipe_resumo() er where er.id=func;
 if n<>0 then raise exception 'FAIL painel de outra empresa mostrou o funcionário'; end if;
 denied:=false;
 begin perform public.equipe_registros(func,current_date-30,current_date); exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL gestor de outra empresa leu registros'; end if;
 denied:=false;
 begin insert into public.tarefas(profile_id,titulo,estimado_min,data_inicio,prazo) values(func,'Invasão',60,current_date,current_date);
 exception when insufficient_privilege then denied:=true; end;
 if not denied then raise exception 'FAIL gestor de outra empresa criou tarefa'; end if;

 -- O funcionário vê a tarefa, começa e o cronômetro vem vinculado.
 reset role; perform set_config('request.jwt.claim.sub',func::text,true); set local role authenticated;
 select count(*) into n from public.tarefas_da_pessoa(func);
 if n<>1 then raise exception 'FAIL funcionário não vê a própria tarefa'; end if;
 ap:=public.comecar_tarefa(t);
 if not exists(select 1 from public.apontamentos where id=ap and tarefa_id=t and status='em_andamento' and modo='ponto') then
  raise exception 'FAIL cronômetro não ficou vinculado à tarefa'; end if;
 if (select status from public.tarefas where id=t)<>'andamento' then raise exception 'FAIL tarefa não foi para andamento'; end if;
 denied:=false;
 begin perform public.comecar_tarefa(t); exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL começou duas vezes com cronômetro rodando'; end if;
 -- Colega não consegue vincular registro à tarefa de outra pessoa.
 reset role; perform set_config('request.jwt.claim.sub',colega::text,true); set local role authenticated;
 denied:=false;
 begin insert into public.apontamentos(profile_id,data,modo,status,approval_status,tipo,descricao,horas_gastas,tarefa_id)
  values(colega,current_date,'manual','finalizado','rascunho','interno','x',1,t);
 exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL registro de outra pessoa vinculado à tarefa'; end if;

 -- Simula o cronômetro parado: 90 minutos registrados na tarefa.
 reset role; perform set_config('request.jwt.claim.sub',func::text,true);
 update public.apontamentos set status='finalizado',hora_inicio=clock_timestamp()-interval '90 minutes',hora_fim=clock_timestamp() where id=ap;
 perform set_config('request.jwt.claim.sub',gestor::text,true); set local role authenticated;
 select logado_min into logado from public.tarefas_da_pessoa(func) where id=t;
 if abs(logado-90)>1 then raise exception 'FAIL horas da tarefa: esperava ~90 min, veio %',logado; end if;
 select * into r from public.equipe_resumo() er where er.id=func;
 if abs(r.min_hoje-90)>1 or r.tarefas_abertas<>1 then raise exception 'FAIL resumo do funcionário: % min, % tarefas',r.min_hoje,r.tarefas_abertas; end if;
 select count(*) into n from public.equipe_registros(func,current_date,current_date) er where er.tarefa_id=t;
 if n<>1 then raise exception 'FAIL registro da tarefa não aparece para o gestor'; end if;

 -- Origem escolhida à mão: só o titular grava, formato fechado, gestor vê.
 reset role; perform set_config('request.jwt.claim.sub',func::text,true); set local role authenticated;
 insert into public.apontamento_origens(apontamento_id,profile_id,contexto) values(ap,func,'app:claude.exe');
 denied:=false;
 begin update public.apontamento_origens set contexto='app:code.exe:abc' where apontamento_id=ap;
 exception when check_violation then denied:=true; end;
 if not denied then raise exception 'FAIL origem com formato inválido'; end if;
 reset role; perform set_config('request.jwt.claim.sub',colega::text,true); set local role authenticated;
 denied:=false;
 begin insert into public.apontamento_origens(apontamento_id,profile_id,contexto) values(ap,colega,'site:x.com');
 exception when insufficient_privilege or unique_violation then denied:=true; end;
 if not denied then raise exception 'FAIL colega gravou origem em registro alheio'; end if;
 select count(*) into n from public.apontamento_origens where apontamento_id=ap;
 if n<>0 then raise exception 'FAIL colega leu origem alheia'; end if;
 reset role; perform set_config('request.jwt.claim.sub',gestor::text,true); set local role authenticated;
 select count(*) into n from public.equipe_registros(func,current_date,current_date) er where er.id=ap and er.origem_contexto='app:claude.exe';
 if n<>1 then raise exception 'FAIL gestor não recebeu a origem manual'; end if;

 -- Concluir.
 reset role; perform set_config('request.jwt.claim.sub',func::text,true); set local role authenticated;
 perform public.concluir_tarefa(t);
 if (select status from public.tarefas where id=t)<>'concluida' then raise exception 'FAIL concluir'; end if;
 denied:=false;
 begin perform public.comecar_tarefa(t); exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL começou tarefa concluída'; end if;

 -- Perfil: a pessoa edita o próprio; foto precisa estar na pasta dela.
 perfil:=public.atualizar_meu_perfil('  Func A Editado ','Analista Contábil',func::text||'/foto.png');
 if perfil.full_name<>'Func A Editado' or perfil.cargo<>'Analista Contábil' then raise exception 'FAIL editar perfil'; end if;
 denied:=false;
 begin perform public.atualizar_meu_perfil('Func A','x',gestor::text||'/foto.png'); exception when raise_exception then denied:=true; end;
 if not denied then raise exception 'FAIL foto na pasta de outra pessoa'; end if;
 denied:=false;
 begin update public.profiles set role='admin' where id=func; exception when insufficient_privilege then denied:=true; end;
 if not denied and (select role from public.profiles where id=func)='admin' then raise exception 'FAIL funcionário virou admin'; end if;
end
$test$;
rollback;
