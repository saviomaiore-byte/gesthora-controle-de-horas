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
 port:55437,persistent:true,createPostgresUser:false,initdbFlags:['--locale=C','--encoding=UTF8'],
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
 const user=randomUUID(),device=randomUUID(),project=randomUUID(),segment=randomUUID();
 await a.query('begin');
 await a.query('insert into auth.users(id,raw_user_meta_data) values($1,$2)',[user,{nome:'Native concurrency fixture'}]);
 await a.query('update public.profiles set active=true where id=$1',[user]);
 await a.query("select set_config('request.jwt.claim.sub',$1,true)",[user]);
 await a.query('set local role authenticated');
 await a.query('insert into public.capture_devices(profile_id,device_id) values($1,$2)',[user,device]);
 await a.query("insert into public.projetos(id,nome,status) values($1,'Concurrent project','em_andamento')",[project]);
 await a.query('commit');
 const time=(await observer.query("select (((now() at time zone 'America/Sao_Paulo')::date-1 + time '09:00') at time zone 'America/Sao_Paulo') as t,now() as captured")).rows[0];
 const rawStart=new Date(time.t), captured=new Date(time.captured);
 const mk=(seconds)=>[{segment_id:segment,start_at:rawStart.toISOString(),end_at:new Date(+rawStart+seconds*1000).toISOString(),
  active_seconds:seconds,context_key:'app:concurrency.exe',context_label:'Concurrent editor',project_id:project}];
 const ingest=(client,version,seconds)=>client.query('select public.ingest_activity_segments_v2($1,$2,$3) as result',
  [device,new Date(+captured+version*1000),JSON.stringify(mk(seconds))]);
 async function begin(client){await client.query('begin');await client.query("select set_config('request.jwt.claim.sub',$1,true)",[user]);await client.query('set local role authenticated');}
 const pidB=(await b.query('select pg_backend_pid() as pid')).rows[0].pid;
 async function race(first,second,expectedError=false){
  await begin(a); await first(a); await begin(b);
  const pending=second(b).then(value=>({value}),error=>({error}));
  let waiting=false;
  for(let i=0;i<100;i++){
   const r=await observer.query("select wait_event_type from pg_stat_activity where pid=$1",[pidB]);
   if(r.rows[0]?.wait_event_type==='Lock'){waiting=true;break;}
   await new Promise(resolve=>setTimeout(resolve,10));
  }
  assert.equal(waiting,true,'second writer must wait on the account lock');
  await a.query('commit');
  const result=await pending;
  if(expectedError){assert.ok(result.error);assert.match(result.error.message,/mais recente|V2/);await b.query('rollback');}
  else{if(result.error)throw result.error;await b.query('commit');}
 }
 await race(client=>ingest(client,0,60),client=>ingest(client,0,60));
 let totals=(await observer.query('select count(*) as n,sum(accounted_seconds) as seconds from public.activity_capture_segments where profile_id=$1',[user])).rows[0];
 assert.equal(totals.n,'1');assert.equal(Number(totals.seconds),60);
 assert.equal((await observer.query('select count(*) as n from public.apontamentos where profile_id=$1',[user])).rows[0].n,'1');
 console.log('PASS concurrent identical replay: one segment, one official entry, 60 seconds');
 await race(client=>ingest(client,2,45),client=>ingest(client,1,60),true);
 assert.equal(Number((await observer.query('select raw_active_seconds from public.activity_capture_segments where profile_id=$1',[user])).rows[0].raw_active_seconds),45);
 console.log('PASS concurrent old version: newer 45-second evidence retained');
 const timerSQL="insert into public.apontamentos(profile_id,projeto_id,data,descricao,modo,status,hora_inicio,hora_fim,tipo) values($1,$2,($3::timestamptz at time zone 'America/Sao_Paulo')::date,'Concurrent manual timer','ponto','finalizado',$3,$4,'projeto')";
 await race(client=>ingest(client,3,60),client=>client.query(timerSQL,[user,project,rawStart,new Date(+rawStart+20000)]));
 let automatic=Number((await observer.query('select accounted_seconds from public.activity_capture_segments where profile_id=$1',[user])).rows[0].accounted_seconds);
 let official=Number((await observer.query('select sum(horas_gastas)*3600 as seconds from public.apontamentos where profile_id=$1',[user])).rows[0].seconds);
 assert.equal(automatic,40);assert.ok(Math.abs(official-60)<0.0001);
 console.log('PASS concurrent capture/manual timer: 40 automatic + 20 manual = 60 seconds');
 // V1 must acquire the same lock and cannot replace a day already handled by V2.
 await race(client=>ingest(client,4,60),client=>client.query('select public.ingest_activity_day($1,($2::timestamptz at time zone \'America/Sao_Paulo\')::date,$3,\'[]\')',[device,rawStart,new Date(+captured+5000)]),true);
 console.log('PASS concurrent V1/V2: legacy writer waits, then rejects mixed day');
 console.log('NATIVE CONCURRENCY SUITE PASS');
}finally{
 for(const client of [a,b,observer])if(client){try{await client.query('rollback');}catch{}try{await client.end();}catch{}}
 try{await server.stop();}catch(e){console.error('Server cleanup:',e.message);process.exitCode=1;}
}
