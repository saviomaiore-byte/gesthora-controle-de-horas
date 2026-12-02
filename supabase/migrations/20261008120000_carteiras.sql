begin;

create table public.carteiras(
 id uuid primary key default gen_random_uuid(),
 nome text not null constraint carteira_nome_valido check(length(trim(nome))>0),
 created_at timestamptz not null default now(),
 created_by uuid not null default auth.uid() references public.profiles(id)
);
create unique index carteiras_nome_uidx on public.carteiras(lower(btrim(nome)));
alter table public.carteiras enable row level security;
revoke all on public.carteiras from public,anon,authenticated;
grant select,insert,update,delete on public.carteiras to authenticated;
create policy carteiras_read on public.carteiras for select to authenticated
 using ((select private.current_role()) is not null);
create policy carteiras_insert on public.carteiras for insert to authenticated
 with check ((select private.current_role()) is not null and created_by=(select auth.uid()));
create policy carteiras_update on public.carteiras for update to authenticated
 using ((select private.current_role()) is not null)
 with check ((select private.current_role()) is not null);
create policy carteiras_delete on public.carteiras for delete to authenticated
 using ((select private.current_role()) is not null);

create table public.carteira_clientes(
 carteira_id uuid not null references public.carteiras(id) on delete cascade,
 cliente_id uuid not null references public.clientes(id) on delete restrict,
 created_at timestamptz not null default now(),
 primary key (carteira_id,cliente_id)
);
alter table public.carteira_clientes enable row level security;
revoke all on public.carteira_clientes from public,anon,authenticated;
grant select,insert,delete on public.carteira_clientes to authenticated;
create policy carteira_clientes_read on public.carteira_clientes for select to authenticated
 using ((select private.current_role()) is not null);
create policy carteira_clientes_insert on public.carteira_clientes for insert to authenticated
 with check ((select private.current_role()) is not null);
create policy carteira_clientes_delete on public.carteira_clientes for delete to authenticated
 using ((select private.current_role()) is not null);

create function public.criar_eventos_carteira(
 p_carteira_id uuid,p_tipo_obrigacao_id uuid,p_responsavel_id uuid,p_vencimento date default null
) returns setof public.eventos
language plpgsql security invoker set search_path='' as $$
declare uid uuid:=auth.uid(); total integer;
begin
 if uid is null or private.current_role() is null then raise exception 'Usuário sem acesso ativo'; end if;
 if not exists(select 1 from public.tipos_obrigacao where id=p_tipo_obrigacao_id) then
  raise exception 'Tipo de obrigação inválido';
 end if;
 if not exists(select 1 from public.profiles where id=p_responsavel_id) then
  raise exception 'Responsável inválido';
 end if;
 select count(*) into total from public.carteira_clientes where carteira_id=p_carteira_id;
 if total=0 then raise exception 'Carteira sem clientes'; end if;
 return query
  insert into public.eventos(cliente_id,tipo_obrigacao_id,responsavel_id,vencimento,created_by)
  select cc.cliente_id,p_tipo_obrigacao_id,p_responsavel_id,p_vencimento,uid
  from public.carteira_clientes cc where cc.carteira_id=p_carteira_id
  returning *;
end $$;
revoke all on function public.criar_eventos_carteira(uuid,uuid,uuid,date) from public,anon,authenticated;
grant execute on function public.criar_eventos_carteira(uuid,uuid,uuid,date) to authenticated;

commit;
