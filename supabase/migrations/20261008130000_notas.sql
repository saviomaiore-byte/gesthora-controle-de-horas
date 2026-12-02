begin;

create table public.notas(
 id uuid primary key default gen_random_uuid(),
 profile_id uuid not null default auth.uid() references public.profiles(id) on delete cascade,
 evento_id uuid references public.eventos(id) on delete set null,
 texto text not null constraint nota_texto_nao_vazio check(length(trim(texto))>0),
 fixada boolean not null default false,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now()
);
create index on public.notas(profile_id);
create index on public.notas(evento_id);

create function public.checar_nota() returns trigger
language plpgsql security invoker set search_path='' as $$
begin
 if tg_op='UPDATE' and new.profile_id is distinct from old.profile_id then
  raise exception 'O dono da nota não pode ser alterado';
 end if;
 if tg_op='INSERT' or new.texto is distinct from old.texto then
  new.updated_at:=now();
 end if;
 return new;
end $$;
revoke all on function public.checar_nota() from public,anon,authenticated;
create trigger trg_checar_nota before insert or update on public.notas
 for each row execute function public.checar_nota();

alter table public.notas enable row level security;
revoke all on public.notas from public,anon,authenticated;
grant select,insert,update,delete on public.notas to authenticated;
create policy notas_read on public.notas for select to authenticated
 using ((select private.current_role()) is not null and profile_id=(select auth.uid()));
create policy notas_insert on public.notas for insert to authenticated
 with check ((select private.current_role()) is not null and profile_id=(select auth.uid()));
create policy notas_update on public.notas for update to authenticated
 using ((select private.current_role()) is not null and profile_id=(select auth.uid()))
 with check ((select private.current_role()) is not null and profile_id=(select auth.uid()));
create policy notas_delete on public.notas for delete to authenticated
 using ((select private.current_role()) is not null and profile_id=(select auth.uid()));

commit;
