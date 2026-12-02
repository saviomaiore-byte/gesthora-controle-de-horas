begin;
do $$
declare
 dono uuid:=gen_random_uuid(); outro uuid:=gen_random_uuid();
 d uuid; cliente uuid:=gen_random_uuid(); tipo uuid; evento uuid:=gen_random_uuid();
 nota uuid:=gen_random_uuid(); nota_vinculada uuid:=gen_random_uuid();
 blocked boolean; n integer; sentinela timestamptz;
begin
 select id into d from public.departments order by name limit 1;
 insert into auth.users(id,raw_user_meta_data) values
  (dono,'{"nome":"Dono Notas"}'),(outro,'{"nome":"Outro Notas"}');
 update public.profiles set active=true,department_id=d where id in(dono,outro);
 update public.profiles set role='manager' where id=dono;

 perform set_config('request.jwt.claim.sub',dono::text,true);
 set local role authenticated;
 insert into public.clientes(id,nome) values(cliente,'Cliente Notas');
 insert into public.tipos_obrigacao(id,nome) values(gen_random_uuid(),'Tipo Notas') returning id into tipo;
 insert into public.eventos(id,cliente_id,tipo_obrigacao_id,responsavel_id) values(evento,cliente,tipo,dono);

 -- texto em branco é rejeitado na criação
 blocked:=false;
 begin insert into public.notas(texto) values('   ');exception when check_violation then blocked:=true;end;
 if not blocked then raise exception 'FAIL texto em branco aceito na criação'; end if;

 -- dono cria nota sem vínculo
 insert into public.notas(id,texto) values(nota,'Nota solta');
 if not exists(select 1 from public.notas where id=nota and profile_id=dono and evento_id is null and fixada=false) then
  raise exception 'FAIL defaults de nota solta';
 end if;

 -- dono cria nota vinculada a um evento
 insert into public.notas(id,evento_id,texto) values(nota_vinculada,evento,'Nota vinculada');
 if not exists(select 1 from public.notas where id=nota_vinculada and evento_id=evento) then
  raise exception 'FAIL nota vinculada ao evento';
 end if;

 -- dono fixa a nota
 update public.notas set fixada=true where id=nota;
 if not exists(select 1 from public.notas where id=nota and fixada=true) then raise exception 'FAIL fixar nota'; end if;

 -- fixar/desafixar não deve bater updated_at (só mudança de texto deve). now() é fixo
 -- durante toda a transação do teste, então um antes/depois comum não distingue nada;
 -- forçamos um valor-sentinela via clock_timestamp() com o trigger desligado e conferimos
 -- que ele sobrevive a uma operação que não mexe no texto.
 reset role;
 alter table public.notas disable trigger trg_checar_nota;
 update public.notas set updated_at=clock_timestamp() where id=nota returning updated_at into sentinela;
 alter table public.notas enable trigger trg_checar_nota;
 perform set_config('request.jwt.claim.sub',dono::text,true);
 set local role authenticated;
 update public.notas set fixada=false where id=nota;
 if not exists(select 1 from public.notas where id=nota and fixada=false and updated_at=sentinela) then
  raise exception 'FAIL fixar/desafixar alterou updated_at indevidamente';
 end if;

 -- dono edita o texto
 update public.notas set texto='Nota solta editada' where id=nota;
 if not exists(select 1 from public.notas where id=nota and texto='Nota solta editada') then
  raise exception 'FAIL editar texto';
 end if;

 -- texto em branco é rejeitado na edição
 blocked:=false;
 begin update public.notas set texto='   ' where id=nota;exception when check_violation then blocked:=true;end;
 if not blocked then raise exception 'FAIL texto em branco aceito na edição'; end if;

 -- dono não pode transferir a própria nota para outra pessoa
 blocked:=false;
 begin update public.notas set profile_id=outro where id=nota;exception when raise_exception then blocked:=true;end;
 if not blocked then raise exception 'FAIL transferência de dono aceita'; end if;

 -- apagar o evento vinculado não apaga a nota, só desfaz o vínculo
 delete from public.eventos where id=evento;
 if not exists(select 1 from public.notas where id=nota_vinculada and evento_id is null) then
  raise exception 'FAIL evento_id não foi desvinculado após apagar o evento';
 end if;
 reset role;

 -- outro usuário não forja profile_id de outra pessoa ao criar uma nota
 perform set_config('request.jwt.claim.sub',outro::text,true);
 set local role authenticated;
 blocked:=false;
 begin insert into public.notas(profile_id,texto) values(dono,'Nota forjada');exception when insufficient_privilege then blocked:=true;end;
 if not blocked then raise exception 'FAIL criação de nota com profile_id forjado aceita'; end if;

 -- outro usuário não lê as notas do dono
 if exists(select 1 from public.notas where id in(nota,nota_vinculada)) then
  raise exception 'FAIL outro usuário lê notas do dono';
 end if;

 -- outro usuário não edita nem apaga a nota do dono (0 linhas afetadas, sem exceção)
 update public.notas set texto='INTRUSÃO' where id=nota;
 get diagnostics n=row_count;
 if n<>0 then raise exception 'FAIL outro usuário editou nota do dono'; end if;
 delete from public.notas where id=nota;
 get diagnostics n=row_count;
 if n<>0 then raise exception 'FAIL outro usuário apagou nota do dono'; end if;
 reset role;

 -- usuário anônimo não lê nada
 set local role anon;
 blocked:=false;
 begin perform * from public.notas;exception when insufficient_privilege then blocked:=true;end;
 if not blocked then raise exception 'FAIL anon leu notas'; end if;
 reset role;
end $$;
rollback;
