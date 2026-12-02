begin;
-- The published pilot is the single Hour Counter database. New accounts are
-- limited to their own records by existing RLS policies and start as employees.
create or replace function public.handle_new_profile()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.profiles(id, full_name, active, role)
  values (
    new.id,
    coalesce(
      nullif(trim(new.raw_user_meta_data->>'nome'), ''),
      nullif(trim(new.raw_user_meta_data->>'full_name'), ''),
      split_part(new.email, '@', 1)
    ),
    true,
    'employee'
  )
  on conflict (id) do nothing;
  return new;
end;
$$;
revoke all on function public.handle_new_profile() from public, anon, authenticated;
commit;
