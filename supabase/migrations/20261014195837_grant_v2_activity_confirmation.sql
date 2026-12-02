-- The public RPC remains SECURITY INVOKER and delegates to a private
-- SECURITY DEFINER implementation that validates auth.uid() and ownership.
-- Granting only this helper lets the wrapper invoke it without exposing the
-- private schema through PostgREST or weakening the public RPC boundary.
grant execute on function private.confirm_v2_project_activity(uuid,uuid,text)
  to authenticated;
