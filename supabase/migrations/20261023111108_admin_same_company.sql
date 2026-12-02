begin;
do $patch$
declare def text; anchor text;
begin
 def:=pg_get_functiondef('public.admin_list_profiles()'::regprocedure);
 anchor:='  order by p.full_name;';
 if position(anchor in def)=0 then raise exception 'Unexpected list definition';end if;
 execute replace(def,anchor,'  where p.empresa_id=(select me.empresa_id from public.profiles me where me.id=auth.uid() and me.active)'||chr(10)||anchor);
 def:=pg_get_functiondef('public.admin_update_profile(uuid,text,text,uuid,boolean,uuid)'::regprocedure);
 anchor:=' if p_user_id=auth.uid()';
 if position(anchor in def)=0 then raise exception 'Unexpected update definition';end if;
 execute replace(def,anchor,$guard$ if not exists(select 1 from public.profiles me join public.profiles target on target.empresa_id=me.empresa_id
   where me.id=auth.uid() and me.active and target.id=p_user_id and p_empresa_id=me.empresa_id) then
  raise exception 'Somente usuários da mesma empresa podem ser administrados';
 end if;
$guard$||anchor);
end $patch$;
commit;
