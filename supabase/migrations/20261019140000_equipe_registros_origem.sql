begin;

-- O painel da equipe mostra o ícone do programa/site de cada registro, igual
-- à tela Registros. A origem (app e chave de contexto 'app:<exe>'/'site:<host>')
-- fica em activity_daily e project_activity_buckets, que cada pessoa só lê
-- para si; o gestor recebe esses dois campos por esta função, que continua
-- exigindo gestor/admin da mesma empresa. O tipo de retorno muda: drop + create.
drop function if exists public.equipe_registros(uuid,date,date);
create function public.equipe_registros(p_profile uuid,p_de date,p_ate date)
returns table(id uuid,data date,descricao text,detalhe text,horas_gastas numeric,hora_inicio timestamptz,
 hora_fim timestamptz,modo text,approval_status text,projeto text,cliente text,empresa text,
 timer_session_id uuid,capture_bucket_id uuid,tarefa_id uuid,origem_app text,origem_contexto text)
language plpgsql stable security definer set search_path='' as $$
#variable_conflict use_column
begin
 if not private.gestor_da_empresa_de(p_profile) then raise exception 'Sem acesso a esta pessoa'; end if;
 if p_de is null or p_ate is null or p_ate<p_de or p_ate-p_de>400 then raise exception 'Período inválido'; end if;
 return query
  select a.id,a.data,a.descricao,a.detalhe,a.horas_gastas::numeric,a.hora_inicio,a.hora_fim,a.modo,a.approval_status,
   pr.nome,c.nome,e.nome,a.timer_session_id,a.capture_bucket_id,a.tarefa_id,
   ad.app,coalesce(ad.context_key,b.context_key)
  from public.apontamentos a
  left join public.projetos pr on pr.id=a.projeto_id
  left join public.clientes c on c.id=a.cliente_id
  left join public.empresas e on e.id=a.empresa_id
  left join lateral (select d.app,d.context_key from public.activity_daily d where d.apontamento_id=a.id limit 1) ad on true
  left join lateral (select x.context_key from public.project_activity_buckets x where x.apontamento_id=a.id limit 1) b on true
  where a.profile_id=p_profile and a.status='finalizado' and a.data between p_de and p_ate
  order by a.data desc,a.hora_inicio nulls last;
end $$;
revoke all on function public.equipe_registros(uuid,date,date) from public,anon;
grant execute on function public.equipe_registros(uuid,date,date) to authenticated;

notify pgrst,'reload schema';
commit;
