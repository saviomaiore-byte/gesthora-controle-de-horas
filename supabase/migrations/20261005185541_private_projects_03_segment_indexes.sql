-- Additive follow-up to migration 3. Index new foreign keys and owner reads;
-- keep the already applied migration/history unchanged.
create index idx_segments_scope_owner_project
 on public.activity_capture_segments(scope_session_id,profile_id,device_id,projeto_id);
create index idx_capture_scope_owner_device
 on public.project_capture_scope_sessions(profile_id,device_id);
create index idx_capture_scope_project
 on public.project_capture_scope_sessions(projeto_id);
