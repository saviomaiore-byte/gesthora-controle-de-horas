begin;
do $test$
declare
 a uuid:=gen_random_uuid(); device uuid:=gen_random_uuid();
 d date:=(now() at time zone 'America/Sao_Paulo')::date-1;
 entry uuid; actual public.apontamentos;
begin
 insert into auth.users(id,raw_user_meta_data) values(a,'{"nome":"Edit activity rollback fixture"}');
 update public.profiles set active=true where id=a;
 insert into public.capture_devices(profile_id,device_id) values(a,device);
 insert into public.capture_days(profile_id,day,captured_at) values(a,d,now());
 insert into public.activity_daily(profile_id,day,context_key,context_label,app,project_hint,detected_seconds,first_seen_at,last_seen_at)
 values(a,d,'app:edit-test.exe','Editor · Projeto A','Editor','A classificar',3600,now()-interval '1 hour',now());
 perform set_config('request.jwt.claim.sub',a::text,true);
 set local role authenticated;
 entry:=public.confirm_daily_activity(d,'app:edit-test.exe','Título original');
 perform public.editar_atividade_confirmada(entry,'Título editado','Descrição detalhada',null,null,null);
 select * into actual from public.apontamentos where id=entry and profile_id=a;
 if actual.descricao<>'Título editado' or actual.detalhe<>'Descrição detalhada' then raise exception 'FAIL title/detail edit'; end if;
 if (select review_label from public.activity_daily where profile_id=a and day=d and context_key='app:edit-test.exe')<>'Título editado'
 then raise exception 'FAIL activity label was not synchronized'; end if;
 begin
  update public.apontamentos set descricao='Edição direta' where id=entry;
  raise exception 'FAIL direct update unexpectedly succeeded';
 exception when raise_exception then
  if sqlerrm='FAIL direct update unexpectedly succeeded' then raise; end if;
 end;
 begin
  perform public.editar_atividade_confirmada(gen_random_uuid(),'Título alheio',null,null,null,null);
  raise exception 'FAIL unknown/foreign entry unexpectedly succeeded';
 exception when raise_exception then
  if sqlerrm='FAIL unknown/foreign entry unexpectedly succeeded' then raise; end if;
 end;
end;
$test$;
rollback;
