begin;

-- Fase 2 da classificação de contextos por cliente/projeto (ver
-- docs/superpowers/specs/2026-10-05-classificacao-contextos-clientes-projetos-design.md).
-- Builds on 20261005185152_private_projects_03_segments.sql and preserves
-- compatibility with 20261005193354_private_projects_04_timers.sql. The V2
-- capture guards (advisory lock, "dia já usa captura V2") are preserved
-- verbatim in every function this migration replaces.

-- One destination per rule/allocation entry: a project (which already carries
-- its own cliente_id/empresa_id columns), or a client without a project, or a
-- company without a client, or nothing (interno). Clientes and empresas are
-- independent personal registries in this product (no cliente->empresa link),
-- so only the project branch can auto-fill a cliente/empresa pair; the other
-- branches are already as specific as they get.
create type private.activity_destination as (
  cliente_id uuid, empresa_id uuid, tipo text
);

create function private.resolve_activity_destination(
  p_projeto_id uuid, p_cliente_id uuid, p_empresa_id uuid
) returns private.activity_destination
language plpgsql stable security definer set search_path='' as $$
declare result private.activity_destination;
begin
  if (p_projeto_id is not null)::int + (p_cliente_id is not null)::int
     + (p_empresa_id is not null)::int > 1 then
    raise exception 'Escolha apenas um destino: projeto, cliente ou empresa';
  end if;
  if p_projeto_id is not null then
    if not private.can_read_project(p_projeto_id) then raise exception 'Projeto sem acesso'; end if;
    select cliente_id,empresa_id into result.cliente_id,result.empresa_id
      from public.projetos where id=p_projeto_id and status='em_andamento' and archived_at is null;
    if not found then raise exception 'Projeto indisponível'; end if;
    result.tipo:='projeto';
  elsif p_cliente_id is not null then
    if not private.can_read_client(p_cliente_id) then raise exception 'Cliente sem acesso'; end if;
    result.cliente_id:=p_cliente_id;
    result.tipo:='projeto';
  elsif p_empresa_id is not null then
    if not private.can_read_empresa(p_empresa_id) then raise exception 'Empresa sem acesso'; end if;
    result.empresa_id:=p_empresa_id;
    result.tipo:='interno';
  else
    result.tipo:='interno';
  end if;
  return result;
end $$;
revoke all on function private.resolve_activity_destination(uuid,uuid,uuid) from public,anon,authenticated;

-- Regras pessoais de contexto: "lembrar esta escolha" por profile_id+context_key.
-- Not yet consulted by ingest/confirm (that is a later phase); this phase only
-- creates the storage and the writer/RLS so rules can be recorded and reused
-- by the review screen once it exists.
create table public.activity_context_rules (
  id uuid primary key default gen_random_uuid(),
  profile_id uuid not null references public.profiles(id) on delete cascade,
  context_key text not null check(length(context_key)<=180 and context_key ~ '^(site|app|project|legacy):[a-z0-9._:-]+$'),
  projeto_id uuid references public.projetos(id) on delete restrict,
  cliente_id uuid references public.clientes(id) on delete restrict,
  empresa_id uuid references public.empresas(id) on delete restrict,
  tipo text not null check(tipo in ('projeto','interno')),
  origem text not null default 'usuario' check(origem in ('usuario','regra_deterministica','ia_confirmada')),
  ativo boolean not null default true,
  created_at timestamptz not null default now(),
  confirmed_at timestamptz,
  last_used_at timestamptz,
  unique(profile_id,context_key)
);
alter table public.activity_context_rules enable row level security;
revoke all on public.activity_context_rules from public,anon,authenticated;
grant select on public.activity_context_rules to authenticated;
create policy activity_context_rules_read on public.activity_context_rules for select to authenticated
  using(profile_id=(select auth.uid()) and (select private.current_role()) is not null);
create index idx_activity_context_rules_profile_active
  on public.activity_context_rules(profile_id,ativo);
create index idx_context_rules_project on public.activity_context_rules(projeto_id);
create index idx_context_rules_client on public.activity_context_rules(cliente_id);
create index idx_context_rules_company on public.activity_context_rules(empresa_id);

create function public.upsert_context_rule(
  p_context_key text, p_projeto_id uuid default null,
  p_cliente_id uuid default null, p_empresa_id uuid default null
) returns uuid
language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); dest private.activity_destination; rule_id uuid;
begin
  if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
  if p_context_key is null or p_context_key !~ '^(site|app|project|legacy):[a-z0-9._:-]+$' or length(p_context_key)>180 then
    raise exception 'Contexto inválido';
  end if;
  dest:=private.resolve_activity_destination(p_projeto_id,p_cliente_id,p_empresa_id);
  insert into public.activity_context_rules(
    profile_id,context_key,projeto_id,cliente_id,empresa_id,tipo,origem,ativo,confirmed_at,last_used_at
  ) values(
    uid,p_context_key,p_projeto_id,dest.cliente_id,dest.empresa_id,dest.tipo,'usuario',true,now(),now()
  )
  on conflict(profile_id,context_key) do update set
    projeto_id=excluded.projeto_id,cliente_id=excluded.cliente_id,empresa_id=excluded.empresa_id,
    tipo=excluded.tipo,origem='usuario',ativo=true,confirmed_at=now(),last_used_at=now()
  returning id into rule_id;
  return rule_id;
end $$;
revoke all on function public.upsert_context_rule(text,uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function public.upsert_context_rule(text,uuid,uuid,uuid) to authenticated;

create function public.deactivate_context_rule(p_context_key text) returns void
language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();
begin
  if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
  update public.activity_context_rules set ativo=false where profile_id=uid and context_key=p_context_key;
end $$;
revoke all on function public.deactivate_context_rule(text) from public,anon,authenticated;
grant execute on function public.deactivate_context_rule(text) to authenticated;

-- Alocações: divisão do tempo de um contexto diário entre um ou mais
-- apontamentos oficiais. Each allocation is immutable evidence of one split;
-- the running total per (profile_id,day,context_key) can never exceed that
-- day's activity_daily.detected_seconds, enforced inside allocate_context_time.
create table public.activity_allocations (
  id uuid primary key default gen_random_uuid(),
  profile_id uuid not null references public.profiles(id) on delete cascade,
  day date not null,
  context_key text not null,
  seconds numeric(12,3) not null check(seconds>0 and seconds<'Infinity'::numeric),
  descricao text not null check(length(btrim(descricao))>0),
  apontamento_id uuid not null unique references public.apontamentos(id) on delete restrict,
  created_at timestamptz not null default now(),
  foreign key(profile_id,day,context_key)
    references public.activity_daily(profile_id,day,context_key) on delete restrict
);
alter table public.activity_allocations enable row level security;
revoke all on public.activity_allocations from public,anon,authenticated;
grant select on public.activity_allocations to authenticated;
create policy activity_allocations_read on public.activity_allocations for select to authenticated
  using(profile_id=(select auth.uid()) and (select private.current_role()) is not null);
create index idx_activity_allocations_context
  on public.activity_allocations(profile_id,day,context_key);

-- Returns the activity_allocations ids it created (not the apontamento ids),
-- since that is what delete_activity_allocation takes to undo a split.
create function public.allocate_context_time(
  p_day date, p_context_key text, p_allocations jsonb
) returns uuid[]
language plpgsql security definer set search_path='' as $$
declare
  uid uuid:=auth.uid(); activity public.activity_daily;
  already_allocated numeric; pending numeric; requested numeric;
  item jsonb; item_seconds numeric; clean_descricao text; dest private.activity_destination;
  entry_id uuid; alloc_id uuid; created_ids uuid[]:=array[]::uuid[];
begin
  if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
  if p_day is null or p_context_key is null or p_allocations is null
     or jsonb_typeof(p_allocations)<>'array' or jsonb_array_length(p_allocations)=0 then
    raise exception 'Informe ao menos uma alocação';
  end if;
  if jsonb_array_length(p_allocations)>20 then raise exception 'Divida em no máximo 20 partes'; end if;
  perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
  if exists(select 1 from public.project_activity_buckets where profile_id=uid and day=p_day) then
    raise exception 'Dia já usa captura V2; não divida pela V1';
  end if;

  select * into activity from public.activity_daily
    where profile_id=uid and day=p_day and context_key=p_context_key for update;
  if not found then raise exception 'Registro diário não encontrado'; end if;
  if activity.apontamento_id is not null then
    raise exception 'Este contexto já usa o apontamento único; não é possível dividir';
  end if;

  select coalesce(sum(seconds),0) into already_allocated
    from public.activity_allocations where profile_id=uid and day=p_day and context_key=p_context_key;
  pending:=activity.detected_seconds-already_allocated;

  select coalesce(sum((value->>'seconds')::numeric),0) into requested
    from jsonb_array_elements(p_allocations);
  if requested<=0 then raise exception 'Informe segundos positivos para cada alocação'; end if;
  if requested>pending then raise exception 'Soma das alocações excede o tempo pendente'; end if;

  for item in select * from jsonb_array_elements(p_allocations) loop
    item_seconds:=(item->>'seconds')::numeric;
    if item_seconds is null or item_seconds<=0 or item_seconds>='Infinity'::numeric
       or item_seconds<>round(item_seconds,3) then
      raise exception 'Cada alocação precisa de segundos positivos com até três casas decimais';
    end if;
    clean_descricao:=nullif(btrim(item->>'descricao'),'');
    if clean_descricao is null or length(clean_descricao)>160 then
      raise exception 'Informe uma descrição válida para cada alocação';
    end if;
    dest:=private.resolve_activity_destination(
      nullif(item->>'projeto_id','')::uuid,
      nullif(item->>'cliente_id','')::uuid,
      nullif(item->>'empresa_id','')::uuid);
    insert into public.apontamentos(
      profile_id,cliente_id,projeto_id,empresa_id,data,descricao,horas_gastas,
      modo,status,approval_status,tipo
    ) values(
      uid,dest.cliente_id,nullif(item->>'projeto_id','')::uuid,dest.empresa_id,
      p_day,clean_descricao,item_seconds/3600,'manual','finalizado','aprovado',dest.tipo
    ) returning id into entry_id;
    insert into public.activity_allocations(profile_id,day,context_key,seconds,descricao,apontamento_id)
      values(uid,p_day,p_context_key,item_seconds,clean_descricao,entry_id)
      returning id into alloc_id;
    created_ids:=created_ids||alloc_id;
  end loop;

  update public.activity_daily set confirmed_seconds=confirmed_seconds+requested,updated_at=now()
    where profile_id=uid and day=p_day and context_key=p_context_key;
  return created_ids;
end $$;
revoke all on function public.allocate_context_time(date,text,jsonb) from public,anon,authenticated;
grant execute on function public.allocate_context_time(date,text,jsonb) to authenticated;

create function public.delete_activity_allocation(p_allocation_id uuid) returns void
language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); alloc public.activity_allocations; entry public.apontamentos;
begin
  if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
  perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
  select * into alloc from public.activity_allocations
    where id=p_allocation_id and profile_id=uid for update;
  if not found then raise exception 'Alocação não encontrada'; end if;
  select * into entry from public.apontamentos where id=alloc.apontamento_id and profile_id=uid for update;
  if not found or entry.approval_status<>'aprovado' or entry.status<>'finalizado'
    or entry.modo<>'manual' or entry.data<>alloc.day
    or abs(entry.horas_gastas-alloc.seconds/3600)>0.00000001 then
    raise exception 'Apontamento da alocação diverge; exclusão cancelada'; end if;
  delete from public.activity_allocations where id=p_allocation_id;
  delete from public.apontamentos
    where id=alloc.apontamento_id and profile_id=uid and approval_status='aprovado';
  if not found then raise exception 'Apontamento da alocação não foi excluído'; end if;
  update public.activity_daily
    set confirmed_seconds=greatest(0,confirmed_seconds-alloc.seconds),updated_at=now()
    where profile_id=uid and day=alloc.day and context_key=alloc.context_key;
end $$;
revoke all on function public.delete_activity_allocation(uuid) from public,anon,authenticated;
grant execute on function public.delete_activity_allocation(uuid) to authenticated;

-- confirm_daily_activity: accept a direct cliente or empresa destination (no
-- project) alongside the existing project path. Preserves every V2 guard,
-- advisory lock and growth/reconfirmation branch from the segments migration
-- verbatim; only the destination resolution is extended.
-- CREATE OR REPLACE cannot change a function's parameter list: the 3 new
-- arguments make this a distinct overload unless the old 4-arg signature is
-- dropped first. Without this drop, Postgres (and PostgREST's RPC routing)
-- would have two live confirm_daily_activity functions and callers of the
-- 4-arg form would silently keep hitting the version with no allocations
-- guard and no cliente/empresa support.
drop function if exists public.confirm_daily_activity(date,text,text,uuid);
create or replace function public.confirm_daily_activity(
  p_day date, p_context_key text, p_title text,
  p_projeto_id uuid default null, p_cliente_id uuid default null, p_empresa_id uuid default null
) returns uuid language plpgsql security definer set search_path='' as $$
declare
  uid uuid:=auth.uid(); activity public.activity_daily; clean_title text:=nullif(btrim(p_title),'');
  dest private.activity_destination; entry_id uuid; existing_entry public.apontamentos;
begin
  if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
  if p_day is null or p_context_key is null or clean_title is null or length(clean_title)>160 then
    raise exception 'Título inválido';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
  if exists(select 1 from public.project_activity_buckets where profile_id=uid and day=p_day) then
    raise exception 'Dia já usa captura V2; não confirme novamente pela V1';
  end if;
  if exists(select 1 from public.activity_allocations
            where profile_id=uid and day=p_day and context_key=p_context_key) then
    raise exception 'Este contexto já foi dividido em alocações; edite pelas alocações';
  end if;
  select * into activity from public.activity_daily
    where profile_id=uid and day=p_day and context_key=p_context_key for update;
  if not found then raise exception 'Registro diário não encontrado'; end if;
  if activity.detected_seconds<=activity.confirmed_seconds then raise exception 'Não há tempo novo para confirmar'; end if;
  if activity.apontamento_id is not null then
    select * into existing_entry from public.apontamentos
      where id=activity.apontamento_id and profile_id=uid and approval_status='aprovado' for update;
    if not found then raise exception 'Apontamento oficial não encontrado'; end if;
    if p_projeto_id is distinct from activity.projeto_id
      or (p_cliente_id is not null and p_cliente_id is distinct from existing_entry.cliente_id)
      or (p_empresa_id is not null and p_empresa_id is distinct from existing_entry.empresa_id)
      or (p_projeto_id is not null)::int+(p_cliente_id is not null)::int+(p_empresa_id is not null)::int>1 then
      raise exception 'Destino já definido para este apontamento';
    end if;
    update public.activity_daily set confirmed_seconds=detected_seconds,review_label=clean_title,updated_at=now()
      where profile_id=uid and day=p_day and context_key=p_context_key;
    update public.apontamentos set horas_gastas=activity.detected_seconds/3600,descricao=clean_title
      where id=activity.apontamento_id and profile_id=uid and data=p_day and approval_status='aprovado';
    if not found then raise exception 'Apontamento oficial não encontrado'; end if;
    return activity.apontamento_id;
  end if;
  dest:=private.resolve_activity_destination(p_projeto_id,p_cliente_id,p_empresa_id);
  insert into public.apontamentos(profile_id,cliente_id,projeto_id,empresa_id,data,descricao,horas_gastas,modo,status,approval_status,tipo)
  values(uid,dest.cliente_id,p_projeto_id,dest.empresa_id,p_day,clean_title,activity.detected_seconds/3600,'manual','finalizado','aprovado',dest.tipo)
  returning id into entry_id;
  update public.activity_daily set confirmed_seconds=detected_seconds,review_label=clean_title,
    apontamento_id=entry_id,projeto_id=p_projeto_id,updated_at=now()
  where profile_id=uid and day=p_day and context_key=p_context_key;
  return entry_id;
end $$;

-- A calculated allocation cannot be reopened and independently inflated.
create function private.guard_activity_allocation_entry() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 if exists(select 1 from public.activity_allocations where apontamento_id=old.id) and
  row(new.profile_id,new.data,new.horas_gastas,new.descricao,new.modo,new.status,new.approval_status,new.projeto_id,new.cliente_id,new.empresa_id)
  is distinct from row(old.profile_id,old.data,old.horas_gastas,old.descricao,old.modo,old.status,old.approval_status,old.projeto_id,old.cliente_id,old.empresa_id) then
  raise exception 'Apontamento calculado pela alocação não pode ser reaberto ou alterado; use as alocações'; end if;
 return new;
end $$;
revoke all on function private.guard_activity_allocation_entry() from public,anon,authenticated;
create trigger trg_guard_activity_allocation_entry before update on public.apontamentos
 for each row execute function private.guard_activity_allocation_entry();

-- Keep privileged writers outside the exposed API schema, with authenticated,
-- ownership-checked entry points and explicit ACLs for every new signature.
alter function public.upsert_context_rule(text,uuid,uuid,uuid) set schema private;
alter function public.deactivate_context_rule(text) set schema private;
alter function public.allocate_context_time(date,text,jsonb) set schema private;
alter function public.delete_activity_allocation(uuid) set schema private;
alter function public.confirm_daily_activity(date,text,text,uuid,uuid,uuid) set schema private;
revoke all on function private.upsert_context_rule(text,uuid,uuid,uuid),
 private.deactivate_context_rule(text),private.allocate_context_time(date,text,jsonb),
 private.delete_activity_allocation(uuid),private.confirm_daily_activity(date,text,text,uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function private.upsert_context_rule(text,uuid,uuid,uuid),
 private.deactivate_context_rule(text),private.allocate_context_time(date,text,jsonb),
 private.delete_activity_allocation(uuid),private.confirm_daily_activity(date,text,text,uuid,uuid,uuid) to authenticated;

create function public.upsert_context_rule(p_context_key text,p_projeto_id uuid default null,p_cliente_id uuid default null,p_empresa_id uuid default null)
 returns uuid language sql security invoker set search_path='' as $$
 select private.upsert_context_rule(p_context_key,p_projeto_id,p_cliente_id,p_empresa_id) $$;
create function public.deactivate_context_rule(p_context_key text) returns void
 language sql security invoker set search_path='' as $$ select private.deactivate_context_rule(p_context_key) $$;
create function public.allocate_context_time(p_day date,p_context_key text,p_allocations jsonb) returns uuid[]
 language sql security invoker set search_path='' as $$ select private.allocate_context_time(p_day,p_context_key,p_allocations) $$;
create function public.delete_activity_allocation(p_allocation_id uuid) returns void
 language sql security invoker set search_path='' as $$ select private.delete_activity_allocation(p_allocation_id) $$;
create function public.confirm_daily_activity(p_day date,p_context_key text,p_title text,p_projeto_id uuid default null,p_cliente_id uuid default null,p_empresa_id uuid default null)
 returns uuid language sql security invoker set search_path='' as $$
 select private.confirm_daily_activity(p_day,p_context_key,p_title,p_projeto_id,p_cliente_id,p_empresa_id) $$;
revoke all on function public.upsert_context_rule(text,uuid,uuid,uuid),
 public.deactivate_context_rule(text),public.allocate_context_time(date,text,jsonb),
 public.delete_activity_allocation(uuid),public.confirm_daily_activity(date,text,text,uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function public.upsert_context_rule(text,uuid,uuid,uuid),
 public.deactivate_context_rule(text),public.allocate_context_time(date,text,jsonb),
 public.delete_activity_allocation(uuid),public.confirm_daily_activity(date,text,text,uuid,uuid,uuid) to authenticated;
notify pgrst,'reload schema';

commit;
