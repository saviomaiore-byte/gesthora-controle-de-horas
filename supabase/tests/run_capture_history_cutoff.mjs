// Disposable PostgreSQL: verify retention without writing production user data.
import {readFileSync,readdirSync} from 'node:fs';
import {join} from 'node:path';
import {pathToFileURL} from 'node:url';
import {randomUUID,createHash} from 'node:crypto';
import assert from 'node:assert/strict';
const [repo,lab]=process.argv.slice(2);
const {default:EmbeddedPostgres}=await import(pathToFileURL(join(lab,'node_modules/embedded-postgres/dist/index.js')));
const server=new EmbeddedPostgres({databaseDir:join(lab,'cutoff-'+randomUUID()),user:'postgres',password:randomUUID(),
 port:55449,persistent:false,createPostgresUser:false,initdbFlags:['--locale=C','--encoding=UTF8'],
 postgresFlags:['-h','127.0.0.1'],onLog:()=>{},onError:()=>{}});
let db;
try{
 await server.initialise();await server.start();db=server.getPgClient('postgres','127.0.0.1');await db.connect();
 const runner=readFileSync(join(repo,'supabase/tests/run_device_credentials_concurrency.mjs'),'utf8');
 const bootstrap=runner.split('const bootstrap=`')[1].split('`;')[0];
 await db.query(bootstrap);
 for(const name of readdirSync(join(repo,'supabase/migrations')).filter(n=>n.endsWith('.sql')).sort()){
  try{await db.query(readFileSync(join(repo,'supabase/migrations',name),'utf8'));}
  catch(error){throw Error(name+': '+error.message);}
 }
 const cutoff='2026-10-21T03:00:00Z';
 const segment=(start,end,extra={})=>({segment_id:randomUUID(),start_at:start,end_at:end,
  active_seconds:(Date.parse(end)-Date.parse(start))/1000,context_key:'app:notepad.exe',context_label:'Notepad',...extra});
 const old=segment('2026-10-20T23:00:00Z','2026-10-20T23:01:00Z');
 const today=segment('2026-10-21T10:00:00Z','2026-10-21T10:01:00Z');
 const crossing=segment('2026-10-21T02:59:00Z','2026-10-21T03:01:00Z');
 const filter=async input=>(await db.query('select private.filter_capture_history($1::jsonb) result',[JSON.stringify(input)])).rows[0].result;
 assert.deepEqual(await filter([old]),[]);
 assert.deepEqual(await filter([today]),[today]);
 assert.deepEqual(await filter([old,today]),[today]);
 const clipped=(await filter([crossing]))[0];
 assert.equal(Date.parse(clipped.start_at),Date.parse(cutoff));assert.equal(clipped.active_seconds,60);
 assert.deepEqual(await filter([clipped]),[clipped]);
 const partial=segment(crossing.start_at,crossing.end_at,{active_seconds:40,active_intervals:[
  {start_at:'2026-10-21T02:59:10Z',end_at:'2026-10-21T02:59:20Z'},
  {start_at:'2026-10-21T02:59:50Z',end_at:'2026-10-21T03:00:20Z'}]});
 assert.equal((await filter([partial]))[0].active_seconds,20);
 await assert.rejects(()=>filter([{...partial,active_seconds:99}]));
 const future=segment('2026-10-22T03:00:00Z','2026-10-22T03:01:00Z');
 assert.deepEqual(await filter([future]),[future]);
 // Real RPCs with isolated users, including credential and logged-in paths.
 for(const native of [false,true]){
  const user=randomUUID(),device=randomUUID(),attempt=randomUUID(),secret=(native?'B':'A').repeat(43);
  await db.query("insert into auth.users(id,raw_user_meta_data,email) values($1,'{}',$2)",[user,user+'@example.invalid']);
  await db.query('update public.profiles set active=true where id=$1',[user]);
  await db.query("select set_config('request.jwt.claim.sub',$1,false)",[user]);
  const authorized=(await db.query('select public.authorize_capture_device($1,$2,$3,$4) result',
   [device,attempt,createHash('sha256').update(secret).digest('hex'),'native-v1'])).rows[0].result;
  await db.query('select public.activate_capture_device($1,$2,$3)',[device,attempt,secret]);
  const captured=new Date().toISOString();
  if(native)await db.query("select set_config('request.jwt.claim.sub','',false)");
  const earlier=new Date(Date.parse(captured)-2000).toISOString();
  if(native)await db.query('select public.ingest_device_activity_segments_v2($1,$2,$3,$4::jsonb)',[authorized.credential_id,secret,earlier,JSON.stringify([old])]);
  else await db.query('select public.ingest_activity_segments_v2($1,$2,$3::jsonb)',[device,earlier,JSON.stringify([old])]);
  assert.equal(Number((await db.query('select count(*) n from public.activity_capture_segments where profile_id=$1',[user])).rows[0].n),0);
  const ingest=async rows=> native
   ?db.query('select public.ingest_device_activity_segments_v2($1,$2,$3,$4::jsonb)',[authorized.credential_id,secret,captured,JSON.stringify(rows)])
   :db.query('select public.ingest_activity_segments_v2($1,$2,$3::jsonb)',[device,captured,JSON.stringify(rows)]);
  await ingest([old,today,crossing]);await ingest([old,today,crossing]);
  const actual=(await db.query('select raw_start_at,raw_active_seconds from public.activity_capture_segments where profile_id=$1 order by raw_start_at',[user])).rows;
  assert.equal(actual.length,2);assert.equal(Number(actual[0].raw_active_seconds),60);
  assert(actual.every(r=>r.raw_start_at>=new Date(cutoff)));
  if(native){
   const result=(await db.query("select public.ingest_device_activity_day($1,$2,'2026-10-20',now(),'[]') result",[authorized.credential_id,secret])).rows[0].result;
   assert.equal(result.ok,true);assert.equal(result.result,0);
  }else{
   assert.equal((await db.query("select public.ingest_activity_day($1,'2026-10-20',now(),'[]') n",[device])).rows[0].n,0);
   assert.equal((await db.query("select public.ingest_activity_daily_urls($1,'2026-10-20',now(),'[]') n",[device])).rows[0].n,0);
  }
  assert.equal(Number((await db.query("select count(*) n from public.capture_days where profile_id=$1 and day<'2026-10-21'",[user])).rows[0].n),0);
 }
 const v1user=randomUUID(),v1device=randomUUID();
 await db.query("insert into auth.users(id,raw_user_meta_data,email) values($1,'{}',$2)",[v1user,v1user+'@example.invalid']);
 await db.query('update public.profiles set active=true where id=$1',[v1user]);
 await db.query("select set_config('request.jwt.claim.sub',$1,false)",[v1user]);
 const v1row={minute_start:'2026-10-21T11:00:00Z',active_seconds:60,context_key:'app:notepad.exe',context_label:'Notepad',app:'notepad.exe',project_hint:'A classificar'};
 await db.query("select public.ingest_activity_day($1,'2026-10-21',now(),$2::jsonb)",[v1device,JSON.stringify([v1row])]);
 assert.equal(Number((await db.query("select detected_seconds n from public.activity_daily where profile_id=$1 and day='2026-10-21'",[v1user])).rows[0].n),60);
 await db.query("select public.ingest_activity_day($1,'2026-10-20',now(),$2::jsonb)",[v1device,JSON.stringify([{...v1row,minute_start:'2026-10-20T11:00:00Z'}])]);
 assert.equal(Number((await db.query('select count(*) n from public.activity_daily where profile_id=$1',[v1user])).rows[0].n),1);
 console.log('PASS cutoff: old/mixed/current batches, Sao Paulo midnight clipping, partial activity, retry, legacy and native RPCs, V1/URLs ignored');
}finally{await db?.end();await server.stop();}
