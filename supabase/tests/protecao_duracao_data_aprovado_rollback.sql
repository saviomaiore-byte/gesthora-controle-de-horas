begin;
do $$
declare
 owner uuid:=gen_random_uuid(); entry_id uuid:=gen_random_uuid(); d uuid;
 blocked boolean; rev integer; result jsonb;
begin
 select id into d from public.departments order by name limit 1;
 insert into auth.users(id,raw_user_meta_data) values(owner,'{"nome":"Protecao Duracao Teste"}');
 update public.profiles set active=true,department_id=d where id=owner;

 -- Fixture: insere já aprovado direto, ignorando RLS (não é o que está sob
 -- teste aqui — o teste é o que acontece ao tentar UPDATE depois). A trigger
 -- continua valendo mesmo com row_security off, por isso o JWT já precisa
 -- estar setado aqui (ela exige auth.uid()/current_role() não nulos).
 perform set_config('request.jwt.claim.sub',owner::text,true);
 set local row_security=off;
 insert into public.apontamentos(id,profile_id,data,descricao,horas_gastas,hora_inicio,hora_fim,modo,status,approval_status,tipo)
 values(entry_id,owner,current_date,'Atividade aprovada teste',2,
  (current_date::timestamp+interval '9 hours') at time zone 'America/Sao_Paulo',
  (current_date::timestamp+interval '11 hours') at time zone 'America/Sao_Paulo',
  'manual','finalizado','aprovado','interno');
 set local row_security=on;

 set local role authenticated;

 -- Duração direta por REST: deve voltar a ser bloqueada.
 blocked:=false;
 begin update public.apontamentos set horas_gastas=99 where id=entry_id;
 exception when raise_exception then blocked:=true; end;
 if not blocked then raise exception 'FAIL duracao editavel direto por REST'; end if;
 if (select horas_gastas from public.apontamentos where id=entry_id)<>2 then
  raise exception 'FAIL duracao foi alterada apesar do bloqueio'; end if;

 -- Data direta por REST: deve voltar a ser bloqueada.
 blocked:=false;
 begin update public.apontamentos set data=current_date-1 where id=entry_id;
 exception when raise_exception then blocked:=true; end;
 if not blocked then raise exception 'FAIL data editavel direto por REST'; end if;

 -- Horário de início/fim (sem mudar a duração total) continua livre.
 update public.apontamentos set
  hora_inicio=(current_date::timestamp+interval '10 hours') at time zone 'America/Sao_Paulo',
  hora_fim=(current_date::timestamp+interval '12 hours') at time zone 'America/Sao_Paulo'
 where id=entry_id;
 if not exists(select 1 from public.apontamentos where id=entry_id
   and hora_inicio=(current_date::timestamp+interval '10 hours') at time zone 'America/Sao_Paulo') then
  raise exception 'FAIL horario deixou de ser editavel'; end if;

 -- Descrição/destino continuam livres, sem mudar duração nem data.
 update public.apontamentos set descricao='Atividade renomeada' where id=entry_id;
 if (select descricao from public.apontamentos where id=entry_id)<>'Atividade renomeada' then
  raise exception 'FAIL descricao deixou de ser editavel'; end if;

 -- O caminho auditado (editar_registro_completo) continua mudando duração e
 -- data normalmente — é exatamente pra isso que ele existe.
 select record_revision into rev from public.apontamentos where id=entry_id;
 result:=public.editar_registro_completo(entry_id,
  jsonb_build_object('descricao','Atividade editada via RPC','data',(current_date-2)::text,'seconds',10800),rev);
 if (result->>'horas_gastas')::numeric<>3 or (result->>'data')::date<>current_date-2 then
  raise exception 'FAIL editar_registro_completo nao mudou duracao/data'; end if;
 reset role;
end $$;
rollback;
