-- equipe_pendentes is only called by the signed-in web app (Team screen).
-- Align its grants with equipe_registros / tarefas_da_pessoa: no PUBLIC/anon.
-- The 7 device RPCs keep anon EXECUTE: the agent calls them with only the
-- publishable key and authenticates each call with its own credential+secret.
revoke execute on function public.equipe_pendentes(uuid, date, date) from public, anon;
grant execute on function public.equipe_pendentes(uuid, date, date) to authenticated;
notify pgrst, 'reload schema';
