-- Registros criados pela revisão passam a informar o contexto capturado, para
-- o ícone não depender do título. Transforma o texto vivo da função.
do $mig$
declare def text; a text:='coalesce(ad.context_key,b.context_key,o.contexto)'; j text:='left join public.apontamento_origens o on o.apontamento_id=a.id';
begin
 def:=pg_get_functiondef('public.equipe_registros(uuid,date,date)'::regprocedure);
 if def like '%activity_capture_splits%' then raise notice 'já aplicado'; return; end if;
 if (length(def)-length(replace(def,a,'')))/length(a)<>1 or (length(def)-length(replace(def,j,'')))/length(j)<>1 then raise exception 'texto vivo diferente do esperado'; end if;
 def:=replace(replace(def,a,'coalesce(ad.context_key,b.context_key,sp.context_key,o.contexto)'),j,
  E'left join lateral (select x.context_key from public.activity_capture_splits x where x.child_entry_id=a.id limit 1) sp on true\n  '||j);
 execute def;
end $mig$;
