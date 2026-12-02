-- Run as postgres. Tests Storage metadata authorization; no binary files uploaded.
-- Every fixture and permission change is rolled back.
begin;
do $test$
declare
 a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid();
 pa uuid:=gen_random_uuid(); pb uuid:=gen_random_uuid();
 object_id uuid:=gen_random_uuid(); disposable uuid:=gen_random_uuid();
 own_key text; other_key text; denied boolean; n integer;
begin
 if not exists(select 1 from storage.buckets where id='project-covers'
   and public=false and file_size_limit=5242880
   and allowed_mime_types @> array['image/jpeg','image/png','image/webp']::text[]
   and cardinality(allowed_mime_types)=3) then
  raise exception 'FAIL private bucket, size or MIME configuration'; end if;
 insert into auth.users(id,raw_user_meta_data)
 values(a,'{"nome":"Cover fixture A"}'),(b,'{"nome":"Cover fixture B"}');
 update public.profiles set active=true where id in(a,b);
 perform set_config('request.jwt.claim.sub',b::text,true);
 set local role authenticated;
 insert into public.projetos(id,nome) values(pb,'Cover B');
 perform set_config('request.jwt.claim.sub',a::text,true);
 insert into public.projetos(id,nome) values(pa,'Cover A');
 own_key:=a::text||'/'||pa::text||'/cover.webp';
 other_key:=b::text||'/'||pb::text||'/cover.webp';
 insert into storage.objects(id,bucket_id,name,metadata)
 values(object_id,'project-covers',own_key,'{"mimetype":"image/webp","size":128}');
 if not exists(select 1 from storage.objects where id=object_id) then
  raise exception 'FAIL owner cannot insert/read own cover'; end if;
 update public.projetos set cover_key=own_key where id=pa;
 update storage.objects set metadata='{"mimetype":"image/webp","size":256}' where id=object_id;
 get diagnostics n=row_count;
 if n<>1 then raise exception 'FAIL owner cannot replace cover metadata'; end if;
 -- Upserts require INSERT, SELECT and UPDATE permissions together.
 insert into storage.objects(bucket_id,name,metadata)
 values('project-covers',own_key,'{"mimetype":"image/webp","size":300}')
 on conflict(bucket_id,name collate "C") where archived_at is null
 do update set metadata=excluded.metadata;
 if not exists(select 1 from storage.objects where id=object_id and metadata->>'size'='300') then
  raise exception 'FAIL owner cannot upsert own cover'; end if;

 denied:=false;
 begin insert into storage.objects(bucket_id,name) values('project-covers',a::text||'/'||pb::text||'/forged.webp');
 exception when insufficient_privilege then denied:=true; end;
 if not denied then raise exception 'FAIL A can upload to B project with own prefix'; end if;
 denied:=false;
 begin insert into storage.objects(bucket_id,name) values('project-covers',other_key);
 exception when insufficient_privilege then denied:=true; end;
 if not denied then raise exception 'FAIL A can upload using B prefix'; end if;
 denied:=false;
 begin insert into storage.objects(bucket_id,name) values('project-covers',a::text||'/not-a-uuid/cover.webp');
 exception when insufficient_privilege then denied:=true; end;
 if not denied then raise exception 'FAIL malformed project ID accepted'; end if;
 denied:=false;
 begin insert into storage.objects(bucket_id,name) values('project-covers',a::text||'/'||pa::text||'/nested/cover.webp');
 exception when insufficient_privilege then denied:=true; end;
 if not denied then raise exception 'FAIL nested path accepted'; end if;
 denied:=false;
 begin update storage.objects set name=a::text||'/'||pb::text||'/moved.webp' where id=object_id;
 exception when insufficient_privilege then denied:=true; end;
 if not denied then raise exception 'FAIL owner can move cover to foreign project'; end if;
 denied:=false;
 begin update public.projetos set cover_key='https://example.test/storage/v1/object/sign/project-covers/'||own_key||'?token=fake' where id=pa;
 exception when check_violation then denied:=true; end;
 if not denied then raise exception 'FAIL signed URL stored as cover_key'; end if;
 denied:=false;
 begin update public.projetos set cover_key=other_key where id=pa;
 exception when check_violation then denied:=true; end;
 if not denied then raise exception 'FAIL foreign cover_key stored'; end if;

 perform set_config('request.jwt.claim.sub',b::text,true);
 if exists(select 1 from storage.objects where bucket_id='project-covers' and name=own_key) then
  raise exception 'FAIL B can read A cover by direct path'; end if;
 update storage.objects set metadata='{}' where id=object_id;
 get diagnostics n=row_count;
 if n<>0 then raise exception 'FAIL B can update A cover'; end if;
 -- Supabase protects direct SQL deletes. Enable its internal flag ONLY for
 -- this rollback test of disposable metadata; real deletion uses Storage API.
 perform set_config('storage.allow_delete_query','true',true);
 delete from storage.objects where id=object_id;
 get diagnostics n=row_count;
 if n<>0 then raise exception 'FAIL B can delete A cover'; end if;
 reset role;
 set local role anon;
 perform set_config('request.jwt.claim.sub','',true);
 if exists(select 1 from storage.objects where bucket_id='project-covers' and name=own_key) then
  raise exception 'FAIL anonymous direct read'; end if;
 denied:=false;
 begin insert into storage.objects(bucket_id,name) values('project-covers',own_key||'-anon');
 exception when insufficient_privilege then denied:=true; end;
 if not denied then raise exception 'FAIL anonymous upload'; end if;
 reset role;
 update public.profiles set active=false where id=a;
 perform set_config('request.jwt.claim.sub',a::text,true);
 set local role authenticated;
 if exists(select 1 from storage.objects where id=object_id) then
  raise exception 'FAIL inactive owner can read cover'; end if;
 denied:=false;
 begin insert into storage.objects(bucket_id,name) values('project-covers',own_key||'-inactive');
 exception when insufficient_privilege then denied:=true; end;
 if not denied then raise exception 'FAIL inactive owner can upload'; end if;
 reset role;
 update public.profiles set active=true where id=a;
 set local role authenticated;
 insert into storage.objects(id,bucket_id,name) values(disposable,'project-covers',own_key||'-disposable');
 delete from storage.objects where id=disposable;
 get diagnostics n=row_count;
 if n<>1 then raise exception 'FAIL owner cannot delete own cover'; end if;
 update public.projetos set cover_key=null where id=pa;
 reset role;
end;
$test$;
rollback;
