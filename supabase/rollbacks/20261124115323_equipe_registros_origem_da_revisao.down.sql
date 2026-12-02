-- Reversão: a Equipe volta a deduzir o ícone pelo título.
do $mig$
declare def text; a text:='coalesce(ad.context_key,b.context_key,sp.context_key,o.contexto)';
 j text:=E'left join lateral (select x.context_key from public.activity_capture_splits x where x.child_entry_id=a.id limit 1) sp on true\n  ';
begin
 def:=pg_get_functiondef('public.equipe_registros(uuid,date,date)'::regprocedure);
 if position(a in def)=0 or position(j in def)=0 then raise exception 'texto vivo diferente do esperado'; end if;
 execute replace(replace(def,a,'coalesce(ad.context_key,b.context_key,o.contexto)'),j,'');
end $mig$;
