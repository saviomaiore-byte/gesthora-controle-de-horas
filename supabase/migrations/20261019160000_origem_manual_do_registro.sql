begin;

-- Origem (programa ou site) escolhida à mão num registro que não veio da
-- coleta: manual ou cronômetro. Fica numa tabela à parte para não tocar nas
-- regras de edição de public.apontamentos (aprovado, revisão, bucket). A
-- origem da coleta (activity_daily/project_activity_buckets) continua tendo
-- prioridade; esta só preenche quando ela não existe.
create table if not exists public.apontamento_origens(
 apontamento_id uuid primary key references public.apontamentos(id) on delete cascade,
 profile_id uuid not null references public.profiles(id) on delete cascade,
 contexto text not null constraint apontamento_origens_contexto_formato check (
  length(contexto)<=180 and contexto ~ '^(app:[a-z0-9._-]+\.exe|site:[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)*)$'),
 updated_at timestamptz not null default now()
);
create index if not exists apontamento_origens_profile_idx on public.apontamento_origens(profile_id);

alter table public.apontamento_origens enable row level security;
revoke all on public.apontamento_origens from public,anon;
grant select,insert,update,delete on public.apontamento_origens to authenticated;

drop policy if exists apontamento_origens_read_own on public.apontamento_origens;
create policy apontamento_origens_read_own on public.apontamento_origens for select to authenticated
 using (profile_id=(select auth.uid()) and (select private.current_role()) is not null);

-- Só o titular, e só em registro dele.
drop policy if exists apontamento_origens_write_own on public.apontamento_origens;
create policy apontamento_origens_write_own on public.apontamento_origens for all to authenticated
 using (profile_id=(select auth.uid()) and (select private.current_role()) is not null)
 with check (profile_id=(select auth.uid()) and (select private.current_role()) is not null
  and exists(select 1 from public.apontamentos a where a.id=apontamento_id and a.profile_id=(select auth.uid())));

-- Painel da equipe: a origem manual entra como último recurso.
create or replace function public.equipe_registros(p_profile uuid,p_de date,p_ate date)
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
   ad.app,coalesce(ad.context_key,b.context_key,o.contexto)
  from public.apontamentos a
  left join public.projetos pr on pr.id=a.projeto_id
  left join public.clientes c on c.id=a.cliente_id
  left join public.empresas e on e.id=a.empresa_id
  left join lateral (select d.app,d.context_key from public.activity_daily d where d.apontamento_id=a.id limit 1) ad on true
  left join lateral (select x.context_key from public.project_activity_buckets x where x.apontamento_id=a.id limit 1) b on true
  left join public.apontamento_origens o on o.apontamento_id=a.id
  where a.profile_id=p_profile and a.status='finalizado' and a.data between p_de and p_ate
  order by a.data desc,a.hora_inicio nulls last;
end $$;
revoke all on function public.equipe_registros(uuid,date,date) from public,anon;
grant execute on function public.equipe_registros(uuid,date,date) to authenticated;

notify pgrst,'reload schema';
commit;
