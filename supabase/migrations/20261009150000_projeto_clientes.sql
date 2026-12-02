begin;

-- Um projeto pode conter vários clientes (pastas), além do campo legado
-- projetos.cliente_id (no máximo um cliente). As duas formas não podem
-- coexistir no mesmo projeto: o fechamento diário (reconcile_activity_
-- segments) precisaria de um único dono para o cliente de cada registro, e
-- misturar as duas origens tornaria essa escolha ambígua.
create table public.projeto_clientes (
 projeto_id uuid not null references public.projetos(id) on delete cascade,
 cliente_id uuid not null references public.clientes(id),
 created_at timestamptz not null default now(),
 created_by uuid not null default auth.uid() references public.profiles(id),
 primary key(projeto_id,cliente_id)
);
create index idx_projeto_clientes_cliente on public.projeto_clientes(cliente_id);

alter table public.projeto_clientes enable row level security;
revoke all on public.projeto_clientes from public,anon,authenticated;
grant select,insert,delete on public.projeto_clientes to authenticated;

create policy projeto_clientes_read on public.projeto_clientes for select to authenticated
 using(private.can_read_project(projeto_id));
create policy projeto_clientes_insert on public.projeto_clientes for insert to authenticated
 with check(created_by=(select auth.uid()) and private.can_manage_project(projeto_id)
  and private.can_read_client(cliente_id));
create policy projeto_clientes_delete on public.projeto_clientes for delete to authenticated
 using(private.can_manage_project(projeto_id));

create function private.checar_projeto_cliente_exclusivo() returns trigger
language plpgsql security definer set search_path='' as $$
declare alvo public.projetos;
begin
 -- Trava a linha do projeto para serializar contra um UPDATE concorrente de
 -- projetos.cliente_id: sem isso, as duas checagens de exclusividade podem
 -- passar ao mesmo tempo e deixar as duas formas coexistindo.
 select * into alvo from public.projetos where id=new.projeto_id for update;
 if alvo.cliente_id is not null then
  raise exception 'Este projeto já usa um único cliente; remova-o antes de adicionar vários clientes.';
 end if;
 return new;
end $$;
revoke all on function private.checar_projeto_cliente_exclusivo() from public,anon,authenticated;
create trigger trg_projeto_cliente_exclusivo before insert on public.projeto_clientes
 for each row execute function private.checar_projeto_cliente_exclusivo();

create function private.checar_cliente_unico_exclusivo() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 -- Mesma trava do lado N:N: o BEFORE trigger de UPDATE roda antes do
 -- heap_update pegar o lock da própria linha, então sem isto um INSERT
 -- concorrente em projeto_clientes pode commitar depois desta checagem
 -- já ter passado.
 perform 1 from public.projetos where id=new.id for update;
 if exists(select 1 from public.projeto_clientes where projeto_id=new.id) then
  raise exception 'Este projeto já tem vários clientes vinculados; remova-os antes de definir um único cliente.';
 end if;
 return new;
end $$;
revoke all on function private.checar_cliente_unico_exclusivo() from public,anon,authenticated;
create trigger trg_cliente_unico_exclusivo before insert or update of cliente_id on public.projetos
 for each row when(new.cliente_id is not null)
 execute function private.checar_cliente_unico_exclusivo();

commit;
