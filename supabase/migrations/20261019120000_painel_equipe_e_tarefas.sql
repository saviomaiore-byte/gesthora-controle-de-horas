begin;

-- Painel da equipe, tarefas atribuídas pelo gestor e perfil editável.
--
-- Regra de acesso pedida: gestor e administrador veem só as pessoas da
-- PRÓPRIA empresa (profiles.empresa_id). A revisão de registros existente
-- (can_review_user: admin vê todos, gestor vê o departamento) não muda —
-- o painel tem a própria regra, aplicada nas funções abaixo.

-- ── Perfil: cargo e foto ────────────────────────────────────────────────
alter table public.profiles
 add column cargo text check (cargo is null or length(btrim(cargo)) between 1 and 80),
 add column avatar_key text check (avatar_key is null or avatar_key ~ '^[0-9a-f-]{36}/[^/]+$');

-- Gestor ou admin ativo da mesma empresa da pessoa-alvo (inclui a si mesmo).
create function private.gestor_da_empresa_de(p_alvo uuid) returns boolean
language sql stable security definer set search_path='' as $$
 select exists(
  select 1 from public.profiles me join public.profiles alvo on alvo.id=p_alvo
  where me.id=auth.uid() and me.active and me.role in ('admin','manager')
    and me.empresa_id is not null and me.empresa_id=alvo.empresa_id)
$$;
revoke all on function private.gestor_da_empresa_de(uuid) from public,anon;
grant execute on function private.gestor_da_empresa_de(uuid) to authenticated;

-- Mesma empresa (qualquer papel): usado só para ver a foto de colegas.
create function private.mesma_empresa_de(p_alvo uuid) returns boolean
language sql stable security definer set search_path='' as $$
 select exists(
  select 1 from public.profiles me join public.profiles alvo on alvo.id=p_alvo
  where me.id=auth.uid() and me.active
    and me.empresa_id is not null and me.empresa_id=alvo.empresa_id)
$$;
revoke all on function private.mesma_empresa_de(uuid) from public,anon;
grant execute on function private.mesma_empresa_de(uuid) to authenticated;

-- A própria pessoa edita nome, cargo e foto; papel, empresa e ativo continuam
-- só com o admin (admin_update_profile).
create function public.atualizar_meu_perfil(p_full_name text,p_cargo text,p_avatar_key text)
returns public.profiles
language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); nome text:=nullif(btrim(p_full_name),''); cargo_limpo text:=nullif(btrim(p_cargo),'');
 resultado public.profiles;
begin
 if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
 if nome is null or length(nome)>120 then raise exception 'Nome inválido'; end if;
 if cargo_limpo is not null and length(cargo_limpo)>80 then raise exception 'Cargo muito longo'; end if;
 if p_avatar_key is not null and split_part(p_avatar_key,'/',1)<>uid::text then
  raise exception 'Foto inválida'; end if;
 update public.profiles set full_name=nome,cargo=cargo_limpo,avatar_key=p_avatar_key
  where id=uid returning * into resultado;
 return resultado;
end $$;
revoke all on function public.atualizar_meu_perfil(text,text,text) from public,anon;
grant execute on function public.atualizar_meu_perfil(text,text,text) to authenticated;

-- Fotos: bucket privado, pasta = id da pessoa. Ela grava a própria; colegas
-- da mesma empresa conseguem ver (URL assinada).
insert into storage.buckets (id,name,public,file_size_limit,allowed_mime_types)
values ('avatars','avatars',false,2097152,array['image/jpeg','image/png','image/webp']::text[])
on conflict (id) do update set public=false,file_size_limit=excluded.file_size_limit,
 allowed_mime_types=excluded.allowed_mime_types;

drop policy if exists avatars_select on storage.objects;
create policy avatars_select on storage.objects for select to authenticated using (
 bucket_id='avatars' and name ~ '^[0-9a-f-]{36}/[^/]+$'
 and ((storage.foldername(name))[1]=(select auth.uid())::text
      or private.mesma_empresa_de(((storage.foldername(name))[1])::uuid)));
drop policy if exists avatars_insert on storage.objects;
create policy avatars_insert on storage.objects for insert to authenticated with check (
 bucket_id='avatars' and name ~ '^[0-9a-f-]{36}/[^/]+$'
 and (storage.foldername(name))[1]=(select auth.uid())::text);
drop policy if exists avatars_update on storage.objects;
create policy avatars_update on storage.objects for update to authenticated
 using (bucket_id='avatars' and (storage.foldername(name))[1]=(select auth.uid())::text)
 with check (bucket_id='avatars' and name ~ '^[0-9a-f-]{36}/[^/]+$' and (storage.foldername(name))[1]=(select auth.uid())::text);
drop policy if exists avatars_delete on storage.objects;
create policy avatars_delete on storage.objects for delete to authenticated using (
 bucket_id='avatars' and (storage.foldername(name))[1]=(select auth.uid())::text);

-- ── Tarefas ─────────────────────────────────────────────────────────────
create table public.tarefas (
 id uuid primary key default gen_random_uuid(),
 profile_id uuid not null references public.profiles(id) on delete cascade,   -- para quem
 created_by uuid not null default auth.uid() references public.profiles(id),
 titulo text not null check (length(btrim(titulo)) between 1 and 160),
 descricao text check (descricao is null or length(descricao)<=4000),
 estimado_min integer not null check (estimado_min between 1 and 60000),
 data_inicio date not null,
 prazo date not null,
 status text not null default 'agendada' check (status in ('agendada','andamento','concluida')),
 concluida_em timestamptz,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 check (prazo>=data_inicio)
);
create index idx_tarefas_pessoa_inicio on public.tarefas(profile_id,data_inicio);

create table public.tarefa_anexos (
 id uuid primary key default gen_random_uuid(),
 tarefa_id uuid not null references public.tarefas(id) on delete cascade,
 storage_key text not null unique check (storage_key ~ '^[0-9a-f-]{36}/[^/]+$'),
 nome text not null check (length(nome) between 1 and 200),
 mime text,
 tamanho bigint check (tamanho is null or tamanho>=0),
 created_by uuid not null default auth.uid() references public.profiles(id),
 created_at timestamptz not null default now(),
 check (split_part(storage_key,'/',1)=tarefa_id::text)
);
create index idx_tarefa_anexos_tarefa on public.tarefa_anexos(tarefa_id);

alter table public.tarefas enable row level security;
alter table public.tarefa_anexos enable row level security;
revoke all on public.tarefas,public.tarefa_anexos from public,anon,authenticated;
grant select,insert,update,delete on public.tarefas,public.tarefa_anexos to authenticated;

-- Quem recebe a tarefa vê; gestor/admin da mesma empresa vê e gerencia.
-- A pessoa só muda o status pelas funções comecar_tarefa/concluir_tarefa.
create policy tarefas_read on public.tarefas for select to authenticated using (
 (select private.current_role()) is not null
 and (profile_id=(select auth.uid()) or private.gestor_da_empresa_de(profile_id)));
create policy tarefas_insert on public.tarefas for insert to authenticated with check (
 created_by=(select auth.uid()) and private.gestor_da_empresa_de(profile_id));
create policy tarefas_update on public.tarefas for update to authenticated
 using (private.gestor_da_empresa_de(profile_id)) with check (private.gestor_da_empresa_de(profile_id));
create policy tarefas_delete on public.tarefas for delete to authenticated using (private.gestor_da_empresa_de(profile_id));

create function private.pode_ver_tarefa(p_tarefa uuid) returns boolean
language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.tarefas t where t.id=p_tarefa
  and (t.profile_id=auth.uid() or private.gestor_da_empresa_de(t.profile_id)))
$$;
create function private.pode_gerir_tarefa(p_tarefa uuid) returns boolean
language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.tarefas t where t.id=p_tarefa and private.gestor_da_empresa_de(t.profile_id))
$$;
revoke all on function private.pode_ver_tarefa(uuid),private.pode_gerir_tarefa(uuid) from public,anon;
grant execute on function private.pode_ver_tarefa(uuid),private.pode_gerir_tarefa(uuid) to authenticated;

create policy tarefa_anexos_read on public.tarefa_anexos for select to authenticated using (private.pode_ver_tarefa(tarefa_id));
create policy tarefa_anexos_insert on public.tarefa_anexos for insert to authenticated with check (
 created_by=(select auth.uid()) and private.pode_gerir_tarefa(tarefa_id));
create policy tarefa_anexos_delete on public.tarefa_anexos for delete to authenticated using (private.pode_gerir_tarefa(tarefa_id));

create function private.tocar_tarefa() returns trigger language plpgsql set search_path='' as $$
begin new.updated_at:=now(); return new; end $$;
create trigger trg_tarefas_updated before update on public.tarefas for each row execute function private.tocar_tarefa();

-- Arquivos de inspiração: bucket privado, pasta = id da tarefa.
insert into storage.buckets (id,name,public,file_size_limit)
values ('tarefa-arquivos','tarefa-arquivos',false,20971520)
on conflict (id) do update set public=false,file_size_limit=excluded.file_size_limit;

drop policy if exists tarefa_arquivos_select on storage.objects;
create policy tarefa_arquivos_select on storage.objects for select to authenticated using (
 bucket_id='tarefa-arquivos' and name ~ '^[0-9a-f-]{36}/[^/]+$'
 and private.pode_ver_tarefa(((storage.foldername(name))[1])::uuid));
drop policy if exists tarefa_arquivos_insert on storage.objects;
create policy tarefa_arquivos_insert on storage.objects for insert to authenticated with check (
 bucket_id='tarefa-arquivos' and name ~ '^[0-9a-f-]{36}/[^/]+$'
 and private.pode_gerir_tarefa(((storage.foldername(name))[1])::uuid));
drop policy if exists tarefa_arquivos_delete on storage.objects;
create policy tarefa_arquivos_delete on storage.objects for delete to authenticated using (
 bucket_id='tarefa-arquivos' and name ~ '^[0-9a-f-]{36}/[^/]+$'
 and private.pode_gerir_tarefa(((storage.foldername(name))[1])::uuid));

-- ── Horas na tarefa ─────────────────────────────────────────────────────
-- O cronômetro iniciado em "Começar" leva o id da tarefa; as horas da tarefa
-- são a soma dos registros vinculados a ela.
alter table public.apontamentos add column tarefa_id uuid references public.tarefas(id) on delete set null;
create index idx_apontamentos_tarefa on public.apontamentos(tarefa_id) where tarefa_id is not null;

create function private.checar_tarefa_do_apontamento() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 if new.tarefa_id is not null and (tg_op='INSERT' or new.tarefa_id is distinct from old.tarefa_id) then
  if not exists(select 1 from public.tarefas where id=new.tarefa_id and profile_id=new.profile_id) then
   raise exception 'Tarefa não pertence a esta pessoa'; end if;
 end if;
 return new;
end $$;
revoke all on function private.checar_tarefa_do_apontamento() from public,anon,authenticated;
create trigger trg_apontamento_tarefa before insert or update of tarefa_id on public.apontamentos
 for each row execute function private.checar_tarefa_do_apontamento();

-- "Começar": abre o cronômetro (genérico, sem projeto) já vinculado à tarefa
-- e marca a tarefa em andamento. Pará-lo usa o fluxo normal do cronômetro.
create function public.comecar_tarefa(p_tarefa_id uuid) returns uuid
language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); t public.tarefas; novo uuid;
begin
 if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
 select * into t from public.tarefas where id=p_tarefa_id and profile_id=uid for update;
 if not found then raise exception 'Tarefa não encontrada'; end if;
 if t.status='concluida' then raise exception 'Tarefa já concluída'; end if;
 if exists(select 1 from public.apontamentos where profile_id=uid and status='em_andamento') then
  raise exception 'Você já tem um cronômetro rodando. Pare o atual para começar esta tarefa.'; end if;
 insert into public.apontamentos(profile_id,data,modo,status,approval_status,tipo,descricao,hora_inicio,tarefa_id)
 values(uid,(now() at time zone 'America/Sao_Paulo')::date,'ponto','em_andamento','rascunho','interno',
        left(t.titulo,200),clock_timestamp(),t.id)
 returning id into novo;
 update public.tarefas set status='andamento' where id=t.id and status='agendada';
 return novo;
end $$;
revoke all on function public.comecar_tarefa(uuid) from public,anon;
grant execute on function public.comecar_tarefa(uuid) to authenticated;

create function public.concluir_tarefa(p_tarefa_id uuid) returns public.tarefas
language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); t public.tarefas;
begin
 if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
 select * into t from public.tarefas where id=p_tarefa_id
  and (profile_id=uid or private.gestor_da_empresa_de(profile_id)) for update;
 if not found then raise exception 'Tarefa não encontrada'; end if;
 update public.tarefas set status='concluida',concluida_em=now() where id=t.id returning * into t;
 return t;
end $$;
revoke all on function public.concluir_tarefa(uuid) from public,anon;
grant execute on function public.concluir_tarefa(uuid) to authenticated;

-- Tarefas de uma pessoa com as horas já registradas nelas.
create function public.tarefas_da_pessoa(p_profile uuid)
returns table(id uuid,profile_id uuid,created_by uuid,titulo text,descricao text,estimado_min integer,
 data_inicio date,prazo date,status text,concluida_em timestamptz,created_at timestamptz,logado_min numeric,anexos bigint)
language plpgsql stable security definer set search_path='' as $$
#variable_conflict use_column
begin
 if auth.uid() is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
 if p_profile<>auth.uid() and not private.gestor_da_empresa_de(p_profile) then raise exception 'Sem acesso'; end if;
 return query
  select t.id,t.profile_id,t.created_by,t.titulo,t.descricao,t.estimado_min,t.data_inicio,t.prazo,t.status,
   t.concluida_em,t.created_at,
   coalesce((select sum(a.horas_gastas::numeric)*60 from public.apontamentos a where a.tarefa_id=t.id and a.status='finalizado'),0)::numeric,
   (select count(*) from public.tarefa_anexos x where x.tarefa_id=t.id)
  from public.tarefas t where t.profile_id=p_profile
  order by t.data_inicio,t.created_at;
end $$;
revoke all on function public.tarefas_da_pessoa(uuid) from public,anon;
grant execute on function public.tarefas_da_pessoa(uuid) to authenticated;

-- ── Painel da equipe ────────────────────────────────────────────────────
-- Uma linha por pessoa ativa da empresa de quem pergunta, com as horas que
-- já viraram apontamento (finalizado) hoje, na semana (seg→hoje) e no mês.
create function public.equipe_resumo()
returns table(id uuid,full_name text,cargo text,avatar_key text,role text,trabalhando boolean,
 min_hoje numeric,min_semana numeric,min_mes numeric,tarefas_abertas bigint)
language plpgsql stable security definer set search_path='' as $$
#variable_conflict use_column
declare me public.profiles; hoje date:=(now() at time zone 'America/Sao_Paulo')::date;
begin
 select * into me from public.profiles pf where pf.id=auth.uid() and pf.active;
 if not found or me.role not in ('admin','manager') then raise exception 'Apenas gestores e administradores'; end if;
 if me.empresa_id is null then raise exception 'Seu perfil não tem empresa definida'; end if;
 return query
  select p.id,p.full_name,p.cargo,p.avatar_key,p.role,
   (exists(select 1 from public.apontamentos r where r.profile_id=p.id and r.status='em_andamento')
    or exists(select 1 from public.activity_capture_segments s where s.profile_id=p.id and s.raw_end_at>now()-interval '15 minutes')),
   coalesce(sum(a.horas_gastas::numeric) filter (where a.data=hoje),0)*60,
   coalesce(sum(a.horas_gastas::numeric) filter (where a.data>=date_trunc('week',hoje)::date),0)*60,
   coalesce(sum(a.horas_gastas::numeric),0)*60,
   (select count(*) from public.tarefas t where t.profile_id=p.id and t.status<>'concluida')
  from public.profiles p
  left join public.apontamentos a on a.profile_id=p.id and a.status='finalizado'
   and a.data>=date_trunc('month',hoje)::date and a.data<=hoje
  where p.active and p.empresa_id=me.empresa_id
  group by p.id
  order by p.full_name;
end $$;
revoke all on function public.equipe_resumo() from public,anon;
grant execute on function public.equipe_resumo() to authenticated;

-- Apontamentos de uma pessoa da equipe no período (só o que já virou apontamento).
create function public.equipe_registros(p_profile uuid,p_de date,p_ate date)
returns table(id uuid,data date,descricao text,detalhe text,horas_gastas numeric,hora_inicio timestamptz,
 hora_fim timestamptz,modo text,approval_status text,projeto text,cliente text,empresa text,
 timer_session_id uuid,capture_bucket_id uuid,tarefa_id uuid)
language plpgsql stable security definer set search_path='' as $$
#variable_conflict use_column
begin
 if not private.gestor_da_empresa_de(p_profile) then raise exception 'Sem acesso a esta pessoa'; end if;
 if p_de is null or p_ate is null or p_ate<p_de or p_ate-p_de>400 then raise exception 'Período inválido'; end if;
 return query
  select a.id,a.data,a.descricao,a.detalhe,a.horas_gastas::numeric,a.hora_inicio,a.hora_fim,a.modo,a.approval_status,
   pr.nome,c.nome,e.nome,a.timer_session_id,a.capture_bucket_id,a.tarefa_id
  from public.apontamentos a
  left join public.projetos pr on pr.id=a.projeto_id
  left join public.clientes c on c.id=a.cliente_id
  left join public.empresas e on e.id=a.empresa_id
  where a.profile_id=p_profile and a.status='finalizado' and a.data between p_de and p_ate
  order by a.data desc,a.hora_inicio nulls last;
end $$;
revoke all on function public.equipe_registros(uuid,date,date) from public,anon;
grant execute on function public.equipe_registros(uuid,date,date) to authenticated;

notify pgrst,'reload schema';
commit;
