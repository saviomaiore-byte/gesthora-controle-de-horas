// Disposable native PostgreSQL. Args: repo, pinned TEMP lab. No remote writes.
import {readFileSync,readdirSync} from 'node:fs';
import {join} from 'node:path';
import {pathToFileURL} from 'node:url';
import {randomUUID} from 'node:crypto';
import assert from 'node:assert/strict';
const [repo,lab]=process.argv.slice(2);
const {default:EmbeddedPostgres}=await import(pathToFileURL(join(lab,'node_modules/embedded-postgres/dist/index.js')));
const server=new EmbeddedPostgres({databaseDir:join(lab,'timer-adjust-'+randomUUID()),user:'postgres',password:randomUUID(),
 port:55437,persistent:true,createPostgresUser:false,initdbFlags:['--locale=C','--encoding=UTF8'],
 postgresFlags:['-h','127.0.0.1'],onLog:()=>{},onError:()=>{}});
let a,b,observer,failed=false;
try{
 await server.initialise();await server.start();
 a=server.getPgClient('postgres','127.0.0.1');b=server.getPgClient('postgres','127.0.0.1');observer=server.getPgClient('postgres','127.0.0.1');
 await Promise.all([a.connect(),b.connect(),observer.connect()]);
 const original=readFileSync(join(repo,'supabase/tests/run_activity_segments_concurrency.mjs'),'utf8');
 await a.query(original.match(/const bootstrap=`([\s\S]*?)`;/)[1]);
 for(const name of readdirSync(join(repo,'supabase/migrations')).filter(n=>n.endsWith('.sql')).sort())
  await a.query(readFileSync(join(repo,'supabase/migrations',name),'utf8'));
 try{await a.query(readFileSync(join(repo,'supabase/tests/ajustar_horario_cronometro_rollback.sql'),'utf8'));console.log('PASS timer adjustment SQL');}
 catch(e){failed=true;console.log('FAIL timer adjustment SQL',e.message);await a.query('rollback; reset role');}
 const user=randomUUID(),project=randomUUID(),device=randomUUID();
 await a.query('begin');await a.query('insert into auth.users(id,raw_user_meta_data) values($1,$2)',[user,{nome:'Timer adjustment concurrency'}]);
 await a.query('update public.profiles set active=true where id=$1',[user]);
 await a.query("select set_config('request.jwt.claim.sub',$1,true)",[user]);await a.query('set local role authenticated');
 await a.query('insert into public.capture_devices(profile_id,device_id) values($1,$2)',[user,device]);
 await a.query("insert into public.projetos(id,nome,status) values($1,'Concurrent adjustment','em_andamento')",[project]);
 const entry=(await a.query("insert into public.apontamentos(profile_id,projeto_id,descricao,modo,status,hora_inicio) values($1,$2,'Adjust me','ponto','em_andamento',clock_timestamp()-interval '1 second') returning id",[user,project])).rows[0].id;
 await a.query('select public.stop_project_timer($1)',[entry]);
 const t=(await a.query("select (((now() at time zone 'America/Sao_Paulo')::date-1+time '10:00') at time zone 'America/Sao_Paulo') as t")).rows[0].t;
 const start=new Date(t),end=new Date(+start+600000);
 await a.query('select public.ajustar_horario_cronometro($1,$2,$3)',[entry,start,end]);await a.query('commit');
 async function begin(c){await c.query('begin');await c.query("select set_config('request.jwt.claim.sub',$1,true)",[user]);await c.query('set local role authenticated');}
 const pid=(await b.query('select pg_backend_pid() as pid')).rows[0].pid;
 async function waitLock(){for(let i=0;i<100;i++){if((await observer.query('select wait_event_type from pg_stat_activity where pid=$1',[pid])).rows[0]?.wait_event_type==='Lock')return;await new Promise(r=>setTimeout(r,10));}throw Error('Writer did not wait on actor lock');}
 await begin(a);await a.query('select pg_advisory_xact_lock(hashtextextended($1,0))',[user]);await begin(b);
 const pending=b.query('select public.ajustar_horario_cronometro($1,$2,$3)',[entry,start,end]).then(value=>({value}),error=>({error}));
 await waitLock();let rowError;
 try{await a.query('select id from public.apontamentos where id=$1 for update nowait',[entry]);}catch(error){rowError=error;}
 await a.query('rollback');const adjusted=await pending;
 if(adjusted.error)throw adjusted.error;await b.query('commit');
 assert.equal(rowError,undefined,'Adjustment must acquire actor lock before taking entry row locks');
 console.log('PASS actor lock before row locks: capture cannot deadlock with adjustment');
 const batch=[{segment_id:randomUUID(),start_at:new Date(+start-300000).toISOString(),end_at:new Date(+start+900000).toISOString(),active_seconds:1200,context_key:'app:adjust-concurrent.exe',context_label:'Editor',project_id:project}];
 const stamp=new Date();
 await begin(a);await a.query('select public.ingest_activity_segments_v2($1,$2,$3)',[device,stamp,JSON.stringify(batch)]);await a.query('commit');
 await begin(a);await a.query('select public.ajustar_horario_cronometro($1,$2,$3)',[entry,new Date(+start+300000),new Date(+start+480000)]);
 await begin(b);const captured=b.query('select public.ingest_activity_segments_v2($1,$2,$3)',[device,new Date(+stamp+1000),JSON.stringify(batch)]).then(value=>({value}),error=>({error}));
 await waitLock();await a.query('commit');const synced=await captured;if(synced.error)throw synced.error;await b.query('commit');
 const seconds=Number((await observer.query('select accounted_seconds from public.project_activity_buckets where profile_id=$1',[user])).rows[0].accounted_seconds);
 assert.equal(seconds,1020);console.log('PASS adjustment/offline capture: corrected manual overlap counted once');
 if(!failed)console.log('TIMER ADJUSTMENT NATIVE SUITE PASS');
}catch(error){failed=true;console.error('TIMER ADJUSTMENT FAIL',error.stack||error.message);}
finally{
 for(const c of [a,b,observer])if(c){try{await c.query('rollback');}catch{}try{await c.end();}catch{}}
 try{await server.stop();}catch(e){failed=true;console.error('Cleanup',e.message);}
}
process.exit(failed?1:0);
