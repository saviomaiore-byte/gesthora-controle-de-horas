// Disposable native PostgreSQL; repo + pinned TEMP lab. No remote writes.
import {readFileSync,readdirSync} from 'node:fs';import {join} from 'node:path';
import {pathToFileURL} from 'node:url';import {randomUUID} from 'node:crypto';import assert from 'node:assert/strict';
const [repo,lab]=process.argv.slice(2);
const {default:EmbeddedPostgres}=await import(pathToFileURL(join(lab,'node_modules/embedded-postgres/dist/index.js')));
const server=new EmbeddedPostgres({databaseDir:join(lab,'legacy-race-'+randomUUID()),user:'postgres',password:randomUUID(),port:55437,persistent:true,createPostgresUser:false,initdbFlags:['--locale=C','--encoding=UTF8'],postgresFlags:['-h','127.0.0.1'],onLog:()=>{},onError:()=>{}});
let a,b,o,failed=false;
try{
 await server.initialise();await server.start();
 a=server.getPgClient('postgres','127.0.0.1');b=server.getPgClient('postgres','127.0.0.1');o=server.getPgClient('postgres','127.0.0.1');
 await Promise.all([a.connect(),b.connect(),o.connect()]);
 const original=readFileSync(join(repo,'supabase/tests/run_activity_segments_concurrency.mjs'),'utf8');
 await a.query(original.match(/const bootstrap=`([\s\S]*?)`;/)[1]);
 for(const name of readdirSync(join(repo,'supabase/migrations')).filter(n=>n.endsWith('.sql')).sort())await a.query(readFileSync(join(repo,'supabase/migrations',name),'utf8'));
 const uid=randomUUID(),project=randomUUID(),device=randomUUID();
 async function begin(c){await c.query('begin');await c.query("select set_config('request.jwt.claim.sub',$1,true)",[uid]);await c.query('set local role authenticated');}
 await a.query('begin');await a.query('insert into auth.users(id,raw_user_meta_data) values($1,$2)',[uid,{nome:'Legacy overlap concurrency'}]);
 await a.query('update public.profiles set active=true where id=$1',[uid]);await a.query("select set_config('request.jwt.claim.sub',$1,true)",[uid]);await a.query('set local role authenticated');
 await a.query('insert into public.capture_devices(profile_id,device_id) values($1,$2)',[uid,device]);
 await a.query("insert into public.projetos(id,nome,status) values($1,'Legacy concurrency','em_andamento')",[project]);
 const entry=(await a.query("insert into public.apontamentos(profile_id,projeto_id,descricao,modo,status,hora_inicio) values($1,$2,'Timer','ponto','em_andamento',clock_timestamp()-interval '1 second') returning id",[uid,project])).rows[0].id;
 await a.query('select public.stop_project_timer($1)',[entry]);
 const t=(await a.query("select (((now() at time zone 'America/Sao_Paulo')::date-2+time '10:00') at time zone 'America/Sao_Paulo') t")).rows[0].t;
 const end=new Date(+t+900000);await a.query('select public.ajustar_horario_cronometro($1,$2,$3)',[entry,t,new Date(+t+600000)]);
 const rows=Array.from({length:10},(_,i)=>({minute_start:new Date(+t+600000+i*60000).toISOString(),active_seconds:60,context_key:'app:legacy-race.exe',context_label:'Race',app:'Outros',project_hint:'A classificar'}));
 const day=(await a.query("select ($1::timestamptz at time zone 'America/Sao_Paulo')::date::text d",[t])).rows[0].d;
 await a.query('select public.ingest_activity_day($1,$2,now(),$3)',[device,day,JSON.stringify(rows)]);
 const capture=(await a.query("select public.confirm_daily_activity($1,'app:legacy-race.exe','Race') id",[day])).rows[0].id;await a.query('commit');
 const pid=(await b.query('select pg_backend_pid() pid')).rows[0].pid;
 async function waitLock(){for(let i=0;i<100;i++){if((await o.query('select wait_event_type from pg_stat_activity where pid=$1',[pid])).rows[0]?.wait_event_type==='Lock')return;await new Promise(r=>setTimeout(r,10));}throw Error('Expected owner lock wait');}
 await begin(a);await a.query('select public.ajustar_horario_cronometro($1,$2,$3)',[entry,t,end]);await begin(b);
 const pending=b.query('select public.ajustar_horario_cronometro($1,$2,$3)',[entry,t,end]).then(value=>({value}),error=>({error}));
 await waitLock();await a.query('commit');const r=await pending;if(r.error)throw r.error;await b.query('commit');
 assert.equal(Number((await o.query("select confirmed_seconds from public.activity_daily where profile_id=$1 and context_key='app:legacy-race.exe'",[uid])).rows[0].confirmed_seconds),300);
 assert.ok(Math.abs(Number((await o.query('select horas_gastas*3600 s from public.apontamentos where id=$1',[capture])).rows[0].s)-300)<0.0001);
 assert.equal((await o.query('select count(*) n from private.project_timer_write_context where profile_id=$1',[uid])).rows[0].n,'0');
 console.log('PASS concurrent legacy adjustment/retry: one 300-second debit');
 await begin(a);await a.query('select public.ajustar_horario_cronometro($1,$2,$3)',[entry,t,new Date(+t+720000)]);await begin(b);
 const resend=b.query('select public.ingest_activity_day($1,$2,clock_timestamp(),$3)',[device,day,JSON.stringify(rows)]).then(value=>({value}),error=>({error}));
 await waitLock();await a.query('commit');const rr=await resend;if(rr.error)throw rr.error;await b.query('commit');
 await begin(a);await a.query('select public.ajustar_horario_cronometro($1,$2,$3)',[entry,t,end]);await a.query('commit');
 assert.equal(Number((await o.query("select detected_seconds from public.activity_daily where profile_id=$1 and context_key='app:legacy-race.exe'",[uid])).rows[0].detected_seconds),300);
 console.log('PASS concurrent shrink/offline resend/re-extension: no recreated capture');
 console.log('LEGACY OVERLAP CONCURRENCY PASS');
}catch(e){failed=true;console.error('FAIL',e.stack||e.message);}
finally{for(const c of [a,b,o])if(c){try{await c.query('rollback');await c.end();}catch{}}try{await server.stop();}catch{failed=true;}}
process.exit(failed?1:0);
