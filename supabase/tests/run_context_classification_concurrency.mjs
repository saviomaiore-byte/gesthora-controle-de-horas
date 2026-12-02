// Disposable native PostgreSQL, three connections. Args: repo, pinned TEMP lab.
// Runs the remotely deployed migration chain; --combined also includes parallel
// classification work, reports its failures, and never changes remote data.
import {readFileSync,readdirSync} from 'node:fs';
import {join} from 'node:path';
import {pathToFileURL} from 'node:url';
import {randomUUID} from 'node:crypto';
import assert from 'node:assert/strict';
const [repo,lab,mode]=process.argv.slice(2);
const {default:EmbeddedPostgres}=await import(pathToFileURL(join(lab,'node_modules/embedded-postgres/dist/index.js')));
const server=new EmbeddedPostgres({databaseDir:join(lab,'timer-native-'+randomUUID()),user:'postgres',password:randomUUID(),
 port:55437,persistent:true,createPostgresUser:false,initdbFlags:['--locale=C','--encoding=UTF8'],
 postgresFlags:['-h','127.0.0.1'],onLog:()=>{},onError:()=>{}});
let a,b,observer,suiteFailed=false;
try{
 await server.initialise();await server.start();
 a=server.getPgClient('postgres','127.0.0.1');b=server.getPgClient('postgres','127.0.0.1');observer=server.getPgClient('postgres','127.0.0.1');
 await Promise.all([a.connect(),b.connect(),observer.connect()]);
 const original=readFileSync(join(repo,'supabase/tests/run_activity_segments_concurrency.mjs'),'utf8');
 await a.query(original.match(/const bootstrap=`([\s\S]*?)`;/)[1]);
 // Plain lexicographic sort is enough: every migration filename starts with a
 // YYYYMMDDHHMMSS timestamp, so name order already matches chronological/
 // dependency order. A previous version forced "*context_classification*"
 // files to sort last regardless of timestamp; that broke once
 // project_timers_05/07 (no "context_classification" in their name) needed a
 // type created by context_classification_01, which the hack pushed after
 // them instead of before (commit 1230223 switched back to plain .sort()).
 for(const name of readdirSync(join(repo,'supabase/migrations')).filter(n=>n.endsWith('.sql')).sort()){

  await a.query(readFileSync(join(repo,'supabase/migrations',name),'utf8'));
 }
 console.log('NATIVE',(await a.query('select version() as v')).rows[0].v);
 let failures=0;
 for(const name of readdirSync(join(repo,'supabase/tests')).filter(n=>n.endsWith('_rollback.sql')).sort()){

  try{await a.query(readFileSync(join(repo,'supabase/tests',name),'utf8'));console.log('PASS SQL',name);}
  catch(e){console.log('FAIL SQL',name,e.message);failures++;await a.query('rollback; reset role');}
 }
 if(failures){suiteFailed=true;console.log('SQL FAILURES',failures);}

 const user=randomUUID(),device=randomUUID();
 await a.query('begin');await a.query('insert into auth.users(id,raw_user_meta_data) values($1,$2)',[user,{nome:'Classification concurrency'}]);
 await a.query('update public.profiles set active=true where id=$1',[user]);
 await a.query("select set_config('request.jwt.claim.sub',$1,true)",[user]);await a.query('set local role authenticated');
 const info=(await a.query("select (((now() at time zone 'America/Sao_Paulo')::date-1+time '10:00') at time zone 'America/Sao_Paulo') as t")).rows[0];
 const t=new Date(info.t),ctx='app:classify.exe:split';
 const batch=[0,1].map(i=>({minute_start:new Date(+t+i*60000).toISOString(),active_seconds:60,context_key:ctx,context_label:'Split work',app:'Outros',project_hint:'A classificar'}));
 await a.query("select public.ingest_activity_day($1,($2::timestamptz at time zone 'America/Sao_Paulo')::date,now(),$3)",[device,t,JSON.stringify(batch)]);await a.query('commit');
 async function begin(c){await c.query('begin');await c.query("select set_config('request.jwt.claim.sub',$1,true)",[user]);await c.query('set local role authenticated');}
 const pid=(await b.query('select pg_backend_pid() as pid')).rows[0].pid;
 async function race(first,second,errorPattern){
  await begin(a);const one=await first(a);await begin(b);const wait=second(b).then(value=>({value}),error=>({error}));
  let locked=false;for(let i=0;i<100;i++){if((await observer.query('select wait_event_type from pg_stat_activity where pid=$1',[pid])).rows[0]?.wait_event_type==='Lock'){locked=true;break;}await new Promise(r=>setTimeout(r,10));}
  assert.ok(locked,'Concurrent writer must wait on owner lock');await a.query('commit');const two=await wait;
  if(errorPattern){assert.ok(two.error);assert.match(two.error.message,errorPattern);await b.query('rollback');}
  else{if(two.error)throw two.error;await b.query('commit');}
  return [one,two.value];
 }
 const allocate=(c,seconds,key=ctx)=>c.query("select public.allocate_context_time(($1::timestamptz at time zone 'America/Sao_Paulo')::date,$2,$3) as ids",[t,key,JSON.stringify([{seconds,descricao:'Allocated work'}])]);
 let result=await race(c=>allocate(c,80),c=>allocate(c,60),/excede/);
 const id=result[0].rows[0].ids[0];
 assert.equal(Number((await observer.query('select sum(seconds) as n from public.activity_allocations where profile_id=$1',[user])).rows[0].n),80);
 console.log('PASS concurrent allocations: 80 accepted, exceeding second request refused');
 result=await race(c=>c.query('select public.delete_activity_allocation($1)',[id]),c=>allocate(c,120));
 assert.equal(Number((await observer.query('select confirmed_seconds from public.activity_daily where profile_id=$1 and context_key=$2',[user,ctx])).rows[0].confirmed_seconds),120);
 const next=result[1].rows[0].ids[0];
 console.log('PASS concurrent delete/reallocate: freed balance reused without deadlock');
 await race(c=>c.query('select public.delete_activity_allocation($1)',[next]),c=>c.query('select public.delete_activity_allocation($1)',[next]),/não encontrada/);
 assert.equal(Number((await observer.query('select confirmed_seconds from public.activity_daily where profile_id=$1 and context_key=$2',[user,ctx])).rows[0].confirmed_seconds),0);
 console.log('PASS concurrent duplicate delete: balance returned once');
 await begin(a);
 const single='app:classify.exe:single';
 batch.push({minute_start:new Date(+t+5*60000).toISOString(),active_seconds:60,context_key:single,context_label:'Single work',app:'Outros',project_hint:'A classificar'});
 await a.query("select public.ingest_activity_day($1,($2::timestamptz at time zone 'America/Sao_Paulo')::date,now()+interval '1 second',$3)",[device,t,JSON.stringify(batch)]);await a.query('commit');
 await race(c=>c.query("select public.confirm_daily_activity(($1::timestamptz at time zone 'America/Sao_Paulo')::date,$2,'Single work',null)",[t,single]),c=>allocate(c,30,single),/apontamento único/);
 console.log('PASS concurrent confirm/split: sources cannot be mixed');
 if(!failures)console.log('CONTEXT CLASSIFICATION NATIVE SUITE PASS');
}catch(error){suiteFailed=true;console.error('CLASSIFICATION SUITE FAIL',error.stack||error.message);}
finally{
 for(const c of [a,b,observer])if(c){try{await c.query('rollback');}catch{}try{await c.end();}catch{}}
 try{await server.stop();}catch(e){console.error('Cleanup',e.message);suiteFailed=true;}
}
process.exit(suiteFailed?1:0);

