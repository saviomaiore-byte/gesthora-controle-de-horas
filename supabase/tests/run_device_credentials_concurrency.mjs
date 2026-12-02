// Disposable native PostgreSQL 17, three real connections, no remote writes.
// Args: repository, temporary lab (pinned embedded-postgres/pg installed there).
import {readFileSync,readdirSync} from 'node:fs';
import {join} from 'node:path';
import {pathToFileURL} from 'node:url';
import {randomUUID} from 'node:crypto';
import assert from 'node:assert/strict';
const [repo,lab]=process.argv.slice(2);
const {default:EmbeddedPostgres}=await import(pathToFileURL(join(lab,'node_modules/embedded-postgres/dist/index.js')));
const server=new EmbeddedPostgres({databaseDir:join(lab,'native-'+randomUUID()),user:'postgres',password:randomUUID(),
 port:55447,persistent:true,createPostgresUser:false,initdbFlags:['--locale=C','--encoding=UTF8'],
 postgresFlags:['-h','127.0.0.1'],onLog:()=>{},onError:()=>{}});
let a,b,observer;
try{
 await server.initialise(); await server.start();
 a=server.getPgClient('postgres','127.0.0.1'); b=server.getPgClient('postgres','127.0.0.1'); observer=server.getPgClient('postgres','127.0.0.1');
 await Promise.all([a.connect(),b.connect(),observer.connect()]);
 const bootstrap=`create role anon nologin; create role authenticated nologin;
create schema auth; create schema extensions; create schema storage;
create table auth.users(id uuid primary key,raw_user_meta_data jsonb,email text);
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
grant usage on schema auth,storage to authenticated,anon;
grant execute on function auth.uid() to authenticated,anon;
alter default privileges in schema public grant all on tables to authenticated,anon;
alter default privileges in schema public grant all on sequences to authenticated,anon;
create table storage.buckets(id text primary key,name text not null,public boolean default false,file_size_limit bigint,allowed_mime_types text[]);
create table storage.objects(id uuid primary key default gen_random_uuid(),bucket_id text references storage.buckets(id),name text,metadata jsonb,version text,archived_at timestamptz,is_versioned boolean not null default false);
create unique index objects_bucket_id_name_version_key on storage.objects(bucket_id,name collate "C",version) nulls not distinct;
create unique index idx_objects_current_version on storage.objects(bucket_id,name collate "C") where archived_at is null;
create unique index idx_objects_null_version on storage.objects(bucket_id,name collate "C") where not is_versioned;
alter table storage.objects enable row level security;
grant all on storage.objects to authenticated,anon;
create function storage.foldername(name text) returns text[] language plpgsql immutable as $$
declare parts text[]; begin parts:=string_to_array(name,'/'); return parts[1:array_length(parts,1)-1]; end $$;
create function storage.protect_delete() returns trigger language plpgsql as $$ begin
if coalesce(current_setting('storage.allow_delete_query',true),'false')<>'true' then raise exception 'Direct deletion from storage tables is not allowed' using errcode='42501'; end if; return null; end $$;
create trigger protect_objects_delete before delete on storage.objects for each statement execute function storage.protect_delete();`;
 await a.query(bootstrap);
 for(const name of readdirSync(join(repo,'supabase/migrations')).filter(n=>n.endsWith('.sql')).sort()){
  try{await a.query(readFileSync(join(repo,'supabase/migrations',name),'utf8'));}
  catch(e){throw Error('Migration '+name+': '+e.message);}
 }
 console.log('NATIVE', (await a.query('select version() as v')).rows[0].v);
 for(const name of readdirSync(join(repo,'supabase/tests')).filter(n=>n.endsWith('_rollback.sql')).sort()){
  const start=Date.now();
  await a.query(readFileSync(join(repo,'supabase/tests',name),'utf8'));
  console.log('PASS native',name,Date.now()-start+'ms');
 }

 const user=randomUUID(), other=randomUUID(), device=randomUUID(), attempt=randomUUID();
 const secret='A'.repeat(43), hash=(await import('node:crypto')).createHash('sha256').update(secret).digest('hex');
 await a.query("insert into auth.users(id,raw_user_meta_data,email) values($1,'{}','device-test@example.invalid'),($2,'{}','other@example.invalid')",[user,other]);
 await a.query("update public.profiles set active=true where id in ($1,$2)",[user,other]);
 async function asUser(id,sql,params=[]){await a.query('begin');try{await a.query("select set_config('request.jwt.claim.sub',$1,true)",[id]);await a.query('set local role authenticated');const result=await a.query(sql,params);await a.query('commit');return result.rows[0]?.result;}catch(e){await a.query('rollback');throw e;}}
 async function anon(sql,params=[]){await a.query('begin');try{await a.query('set local role anon');const r=await a.query(sql,params);await a.query('commit');return r.rows[0]?.result;}catch(e){await a.query('rollback');throw e;}}
 const auth=await asUser(user,'select public.authorize_capture_device($1,$2,$3,$4) result',[device,attempt,hash,'native-v1']);
 assert.equal(auth.ok,true);
 const act=await anon('select public.activate_capture_device($1,$2,$3) result',[device,attempt,secret]);
 assert.equal(act.user_id,user);assert.equal(act.credential_id,auth.credential_id);
 assert.deepEqual(await anon('select public.activate_capture_device($1,$2,$3) result',[device,attempt,secret]),act,'retry after lost activation response');
 assert.equal((await anon('select public.capture_device_heartbeat($1,$2) result',[act.credential_id,'B'.repeat(43)])).state,'unauthorized');
 assert.equal((await asUser(other,'select public.revoke_capture_device($1) result',[act.credential_id])).ok,false);
 await assert.rejects(()=>asUser(other,'select public.authorize_capture_device($1,$2,$3,$4) result',[device,randomUUID(),hash,'native-v1']));
 await assert.rejects(()=>anon('select * from private.capture_device_credentials'));
 await a.query('update public.profiles set active=false where id=$1',[user]);
 assert.equal((await anon('select public.capture_device_heartbeat($1,$2) result',[act.credential_id,secret])).state,'inactive');
 await a.query('update public.profiles set active=true where id=$1',[user]);
 // Enrollment and ingestion must acquire the account lock before the credential row.
 await a.query('begin');
 await a.query("select set_config('request.jwt.claim.sub',$1,true)",[user]);
 await a.query('select pg_advisory_xact_lock(hashtextextended($1,0))',[user]);
 await b.query('begin');
 await b.query("set local statement_timeout='5s'");
 const waiting=b.query('select public.capture_device_heartbeat($1,$2)',[act.credential_id,secret])
   .then(()=>b.query('select pg_advisory_xact_lock(hashtextextended($1,0))',[user]))
   .then(()=>({ok:true}),error=>({error}));
 const pid=(await observer.query('select pid from pg_stat_activity where pid=$1',[b.processID])).rows[0].pid;
 for(let i=0;i<100;i++){
   const row=(await observer.query('select wait_event_type from pg_stat_activity where pid=$1',[pid])).rows[0];
   if(row.wait_event_type==='Lock')break;
   if(i===99)throw Error('Concurrent request never reached its lock');
   await new Promise(resolve=>setTimeout(resolve,20));
 }
 let concurrentError;
 try{await a.query('select public.authorize_capture_device($1,$2,$3,$4)',[device,attempt,hash,'native-v1']);}
 catch(error){concurrentError=error;}
 finally{await a.query('rollback');}
 const waitingResult=await waiting;
 await b.query('rollback');
 assert.equal(concurrentError,undefined,'enrollment must not deadlock with device ingestion');
 assert.equal(waitingResult.error,undefined,'device request must finish after enrollment');
 console.log('PASS concurrent enrollment/device lock ordering');
 {
  const now=new Date(), minute=new Date(+now-120000);minute.setUTCSeconds(0,0);
  const day=new Intl.DateTimeFormat('en-CA',{timeZone:'America/Sao_Paulo',year:'numeric',month:'2-digit',day:'2-digit'}).format(minute);
  const rows=[{minute_start:minute.toISOString(),active_seconds:20,context_key:'app:device-test.exe',context_label:'Device test',app:'device-test.exe',project_hint:'A classificar'}];
  const sent=await anon('select public.ingest_device_activity_day($1,$2,$3,$4,$5) result',[act.credential_id,secret,day,now,JSON.stringify(rows)]);
  assert.equal(sent.ok,true);assert.equal((await a.query('select detected_seconds from public.activity_daily where profile_id=$1 and context_key=$2',[user,'app:device-test.exe'])).rows[0].detected_seconds,'20.000');
  assert.equal((await a.query('select count(*) n from public.activity_daily where profile_id=$1',[other])).rows[0].n,'0');
  const project=randomUUID();
  await asUser(user,"insert into public.projetos(id,nome,status) values($1,'Device project','em_andamento')",[project]);
  const start=(await a.query("select (((now() at time zone 'America/Sao_Paulo')::date-1 + time '09:00') at time zone 'America/Sao_Paulo') t")).rows[0].t;
  const segments=[{segment_id:randomUUID(),start_at:start.toISOString(),end_at:new Date(+start+20000).toISOString(),active_seconds:20,context_key:'app:device.exe',context_label:'Device editor',project_id:project}];
  assert.equal((await anon('select public.ingest_device_activity_segments_v2($1,$2,$3,$4) result',[act.credential_id,secret,new Date(),JSON.stringify(segments)])).ok,true);
  assert.equal((await a.query('select count(*) n from public.project_activity_buckets where profile_id=$1 and projeto_id=$2',[user,project])).rows[0].n,'1');
  assert.equal((await anon('select public.close_device_activity_months($1,$2) result',[act.credential_id,secret])).ok,true);
 }
 assert.equal((await asUser(user,'select public.revoke_capture_device($1) result',[act.credential_id])).ok,true);
 assert.equal((await anon('select public.capture_device_heartbeat($1,$2) result',[act.credential_id,secret])).state,'revoked');
 assert.equal((await anon('select public.activate_capture_device($1,$2,$3) result',[device,attempt,secret])).state,'revoked');
 const expiredAttempt=randomUUID(), otherDevice=randomUUID(),otherSecret='C'.repeat(43);
 const otherHash=(await import('node:crypto')).createHash('sha256').update(otherSecret).digest('hex');
 await assert.rejects(()=>anon('select public.authorize_capture_device($1,$2,$3,$4) result',[otherDevice,expiredAttempt,otherHash,'native-v1']));
 const pending=await asUser(other,'select public.authorize_capture_device($1,$2,$3,$4) result',[otherDevice,expiredAttempt,otherHash,'native-v1']);
 assert.notEqual((await asUser(other,'select public.get_capture_device_status() result')).credential_id,act.credential_id);
 await a.query("update private.capture_device_credentials set expires_at=clock_timestamp()-interval '1 second' where id=$1",[pending.credential_id]);
 assert.equal((await anon('select public.activate_capture_device($1,$2,$3) result',[otherDevice,expiredAttempt,otherSecret])).state,'expired');
 const nextAttempt=randomUUID();
 const nextSecret='D'.repeat(43),nextHash=(await import('node:crypto')).createHash('sha256').update(nextSecret).digest('hex');
 const pendingNext=await asUser(other,'select public.authorize_capture_device($1,$2,$3,$4) result',[otherDevice,nextAttempt,nextHash,'native-v1']);
 await a.query('begin');
 await a.query("select set_config('request.jwt.claim.sub',$1,true)",[other]);
 await a.query('select public.revoke_capture_device($1)',[pendingNext.credential_id]);
 const activation=b.query('select public.activate_capture_device($1,$2,$3) result',[otherDevice,nextAttempt,nextSecret]);
 await a.query('commit');
 assert.equal((await activation).rows[0].result.state,'revoked');
 console.log('PASS: device enrollment, retry, account isolation, inactive profile, revocation, ingestion, expiry and concurrent activation/revocation');
} finally {await Promise.allSettled([a?.end(),b?.end(),observer?.end()]);await server.stop();}
