begin;

create table public.eventos(
 id uuid primary key default gen_random_uuid(),
 cliente_id uuid not null references public.clientes(id) on delete restrict,
 tipo_obrigacao_id uuid not null references public.tipos_obrigacao(id) on delete restrict,
 responsavel_id uuid not null references public.profiles(id) on delete restrict,
 status text not null default 'pendente' check(status in ('pendente','em_execucao','concluido','cancelado')),
 vencimento date,
 descricao text constraint evento_descricao_tamanho check(descricao is null or length(descricao)<=500),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 created_by uuid not null default auth.uid() references public.profiles(id)
);
create index on public.eventos(cliente_id);
create index on public.eventos(tipo_obrigacao_id);
create index on public.eventos(responsavel_id);
create index on public.eventos(status);

create function public.checar_evento() returns trigger
language plpgsql security invoker set search_path='' as $$
begin
 if tg_op='UPDATE' and new.created_by is distinct from old.created_by then
  raise exception 'O criador não pode ser alterado';
 end if;
 new.updated_at:=now();
 return new;
end $$;
revoke all on function public.checar_evento() from public,anon,authenticated;
create trigger trg_checar_evento before insert or update on public.eventos
 for each row execute function public.checar_evento();

alter table public.eventos enable row level security;
revoke all on public.eventos from public,anon,authenticated;
grant select,insert,update,delete on public.eventos to authenticated;
create policy eventos_read on public.eventos for select to authenticated
 using ((select private.current_role()) is not null);
create policy eventos_insert on public.eventos for insert to authenticated
 with check ((select private.current_role()) is not null and created_by=(select auth.uid()));
create policy eventos_update on public.eventos for update to authenticated
 using ((select private.current_role()) is not null)
 with check ((select private.current_role()) is not null);
create policy eventos_delete on public.eventos for delete to authenticated
 using ((select private.current_role()) is not null);

commit;
