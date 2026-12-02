begin;

create or replace function public.admin_list_profiles()
returns table(
 id uuid,full_name text,email text,role text,
 department_id uuid,department_name text,active boolean,created_at timestamptz
)
language plpgsql security definer set search_path='' as $$
begin
 if private.current_role() is distinct from 'admin' then raise exception 'Apenas administradores podem listar usuários'; end if;
 return query
  select p.id,p.full_name,u.email::text,p.role,p.department_id,d.name,p.active,p.created_at
  from public.profiles p
  join auth.users u on u.id=p.id
  left join public.departments d on d.id=p.department_id
  order by p.full_name;
end $$;
revoke all on function public.admin_list_profiles() from public,anon;
grant execute on function public.admin_list_profiles() to authenticated;

create or replace function public.admin_update_profile(
 p_user_id uuid,p_full_name text,p_role text,p_department_id uuid,p_active boolean
) returns public.profiles
language plpgsql security definer set search_path='' as $$
declare clean_name text:=nullif(btrim(p_full_name),''); resultado public.profiles;
begin
 if private.current_role() is distinct from 'admin' then raise exception 'Apenas administradores podem editar usuários'; end if;
 if p_user_id=auth.uid() then raise exception 'Use outra conta admin para alterar este perfil'; end if;
 if clean_name is null then raise exception 'Nome inválido'; end if;
 if p_role is null or p_role not in ('employee','manager','admin') then raise exception 'Papel inválido'; end if;
 if p_department_id is not null and not exists(select 1 from public.departments where id=p_department_id) then
  raise exception 'Departamento inválido';
 end if;
 update public.profiles set full_name=clean_name,role=p_role,department_id=p_department_id,active=p_active
  where id=p_user_id returning * into resultado;
 if not found then raise exception 'Usuário não encontrado'; end if;
 return resultado;
end $$;
revoke all on function public.admin_update_profile(uuid,text,text,uuid,boolean) from public,anon;
grant execute on function public.admin_update_profile(uuid,text,text,uuid,boolean) to authenticated;

commit;
