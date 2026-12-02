begin;
do $test$
declare
 a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); device uuid:=gen_random_uuid();
 p1 public.capture_pauses; p2 public.capture_pauses; n integer; denied boolean;
begin
 insert into auth.users(id,raw_user_meta_data) values(a,'{"nome":"Pausa A"}'),(b,'{"nome":"Pausa B"}');
 update public.profiles set active=true where id in(a,b);
 perform set_config('request.jwt.claim.sub',a::text,true); set local role authenticated;

 -- Pausar duas vezes devolve a mesma pausa aberta.
 p1:=public.pausar_agente(); p2:=public.pausar_agente();
 if p1.id<>p2.id or p1.ended_at is not null then raise exception 'FAIL pausa aberta duplicada'; end if;
 select count(*) into n from public.capture_pauses where profile_id=a and ended_at is null;
 if n<>1 then raise exception 'FAIL esperava uma pausa aberta, achou %',n; end if;

 -- Escrita direta é negada: horários só pelas RPCs.
 denied:=false;
 begin insert into public.capture_pauses(profile_id,started_at) values(a,now()-interval '1 day');
 exception when insufficient_privilege then denied:=true; end;
 if not denied then raise exception 'FAIL insert direto permitido'; end if;

 -- Retomar fecha a pausa com fim depois do início; retomar de novo não faz nada.
 p2:=public.retomar_agente();
 if p2.id<>p1.id or p2.ended_at is null or p2.ended_at<=p2.started_at then raise exception 'FAIL retomar'; end if;
 p2:=public.retomar_agente();
 if p2.id is not null then raise exception 'FAIL retomar sem pausa aberta devolveu linha'; end if;

 -- Outra pessoa não enxerga as pausas de A.
 perform set_config('request.jwt.claim.sub',b::text,true);
 select count(*) into n from public.capture_pauses;
 if n<>0 then raise exception 'FAIL RLS deixou B ver pausas de A'; end if;

 -- A função de reconciliação foi remendada para considerar as pausas.
 reset role;
 if position('capture_pauses' in pg_get_functiondef('private.reconcile_activity_segments_for(uuid,uuid,date[])'::regprocedure))=0 then
  raise exception 'FAIL reconcile não considera pausas'; end if;
end
$test$;
rollback;
