// Disposable native PostgreSQL, three connections. Args: repo, pinned TEMP lab.
// Runs every migration in the repository. --combined runs only the SQL suite;
// the default additionally exercises timer concurrency. Never writes remote data.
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
 if(mode==='--combined') {console.log('Combined audit complete');}
 else {
 const user=randomUUID(),device=randomUUID(),project=randomUUID();
 await a.query('begin');await a.query('insert into auth.users(id,raw_user_meta_data) values($1,$2)',[user,{nome:'Timer concurrency fixture'}]);
 await a.query('update public.profiles set active=true where id=$1',[user]);
 await a.query("select set_config('request.jwt.claim.sub',$1,true)",[user]);await a.query('set local role authenticated');
 await a.query('insert into public.capture_devices(profile_id,device_id) values($1,$2)',[user,device]);
 await a.query("insert into public.projetos(id,nome,status) values($1,'Timer concurrent project','em_andamento')",[project]);await a.query('commit');
 async function begin(c){await c.query('begin');await c.query("select set_config('request.jwt.claim.sub',$1,true)",[user]);await c.query('set local role authenticated');}
 const pid=(await b.query('select pg_backend_pid() as pid')).rows[0].pid;
 async function race(first,second,errorPattern){
  await begin(a);const firstResult=await first(a);await begin(b);
  const waiting=second(b).then(value=>({value}),error=>({error}));
  let locked=false;
  for(let i=0;i<100;i++){if((await observer.query('select wait_event_type from pg_stat_activity where pid=$1',[pid])).rows[0]?.wait_event_type==='Lock'){locked=true;break;}await new Promise(r=>setTimeout(r,10));}
  assert.ok(locked,'Second transaction must wait on the owner lock');await a.query('commit');const secondResult=await waiting;
  if(errorPattern){assert.ok(secondResult.error);assert.match(secondResult.error.message,errorPattern);await b.query('rollback');}
  else{if(secondResult.error)throw secondResult.error;await b.query('commit');}
  return [firstResult,secondResult.value];
 }
 const startSQL="insert into public.apontamentos(profile_id,projeto_id,descricao,modo,status,hora_inicio) values($1,$2,'Concurrent project timer','ponto','em_andamento',now()-interval '5 minutes') returning id,timer_session_id,hora_inicio";
 const results=await race(c=>c.query(startSQL,[user,project]),c=>c.query(startSQL,[user,project]),/unique|duplicad/i);
 const entry=results[0].rows[0];
 assert.equal((await observer.query('select count(*) as n from public.project_timer_sessions where profile_id=$1',[user])).rows[0].n,'1');
 console.log('PASS concurrent double start: one open timer and one session');
 await race(c=>c.query('select public.stop_project_timer($1) as result',[entry.id]),c=>c.query('select public.stop_project_timer($1) as result',[entry.id])).then(([one,two])=>assert.deepEqual(one.rows[0].result,two.rows[0].result));
 assert.equal((await observer.query('select count(*) as n from public.apontamentos where timer_session_id=$1',[entry.timer_session_id])).rows[0].n,'1');
 console.log('PASS concurrent double stop: same saved receipt, one finalized entry');
 // Completion waiting behind start sees the newly committed open timer.
 let start=await race(c=>c.query(startSQL,[user,project]),c=>c.query("update public.projetos set status='concluido' where id=$1",[project]),/Pare o cronômetro/);
 console.log('PASS concurrent start/completion: running timer prevents completion');
 const secondEntry=start[0].rows[0];
 const rawStart=new Date(secondEntry.hora_inicio);
 const batch=[{segment_id:randomUUID(),start_at:rawStart.toISOString(),end_at:new Date(+rawStart+60000).toISOString(),active_seconds:60,context_key:'app:timer-race.exe',context_label:'Timer race',project_id:project}];
 await race(c=>c.query('select public.stop_project_timer($1)',[secondEntry.id]),c=>c.query('select public.ingest_activity_segments_v2($1,clock_timestamp(),$2)',[device,JSON.stringify(batch)]));
 assert.equal(Number((await observer.query('select sum(accounted_seconds) as n from public.activity_capture_segments where profile_id=$1',[user])).rows[0].n),0);
 console.log('PASS concurrent stop/offline capture: manual interval excluded');
 // Reverse ordering: completion commits first and concurrent start is rejected.
 await race(c=>c.query("update public.projetos set status='concluido' where id=$1",[project]),c=>c.query(startSQL,[user,project]),/concluído|arquivado/);
 console.log('PASS concurrent completion/start: closed project rejects timer');
 if(!failures)console.log('PROJECT TIMERS NATIVE SUITE PASS');
 }
}catch(error){
 suiteFailed=true;console.error('PROJECT TIMERS SUITE FAIL',error.stack||error.message);
}finally{
 for(const c of [a,b,observer])if(c){try{await c.query('rollback');}catch{}try{await c.end();}catch{}}
 try{await server.stop();}catch(e){console.error('Server cleanup',e.message);suiteFailed=true;}
}
// embedded-postgres installs an asynchronous exit hook which resets the code
// on natural beforeExit. Explicit exit preserves the result after cleanup.
process.exit(suiteFailed?1:0);
