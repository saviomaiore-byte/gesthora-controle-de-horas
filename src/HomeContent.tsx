import {useEffect,useMemo,useState} from 'react';
import type {KeyboardEvent,PointerEvent} from 'react';
import type {SupabaseClient} from '@supabase/supabase-js';
import {Link} from 'react-router-dom';
import type {Connection} from './extension';
import {HomeTimer} from './HomeTimer';
import {onTimerChanged} from './timerBus';
import {faixasEmAtividade,segundosDe,type Faixa,type Cronometro,type PausaAgente} from './activityTotal';
import {KOMUNIC,separarLoginKomunic,tempoPorContexto,type Tempo,type TrechoV1,type TrechoV2} from './productivity';
import {ProductivityMeter} from './ProductivityMeter';

type Row={context_key:string;context_label:string;review_label:string|null;app:string;detected_seconds:number;confirmed_seconds:number;first_seen_at:string;last_seen_at:string;
 /* Dia da captura V2: a linha vem dos trechos e não tem revisão para mostrar aqui. */
 soCaptura?:boolean};
type Filtro='todas'|'revisar'|'confirmadas';

/* O banco devolve no máximo 1000 linhas por consulta; um dia cheio passa disso. */
const PAGINA=1000;
async function todas<T>(busca:(de:number,ate:number)=>PromiseLike<{data:unknown;error:unknown}>):Promise<T[]|null>{
 const out:T[]=[];
 for(let de=0;;de+=PAGINA){
  const {data,error}=await busca(de,de+PAGINA-1);
  if(error)return null;
  const lote=(data||[]) as T[];
  out.push(...lote);
  if(lote.length<PAGINA)return out;
 }
}
const localDay=()=>{const d=new Date();return [d.getFullYear(),String(d.getMonth()+1).padStart(2,'0'),String(d.getDate()).padStart(2,'0')].join('-')};
const dur=(s:number)=>{const m=Math.floor(s/60),h=Math.floor(m/60);return h?`${h}h ${String(m%60).padStart(2,'0')}`:`${m}min`};
const hhmm=(iso:string)=>new Date(iso).toLocaleTimeString('pt-BR',{hour:'2-digit',minute:'2-digit'});
// context_label já é o rótulo mais específico disponível (título da conversa,
// nome do documento, pasta do VS Code, título da aba) — calculado no servidor.
// Não sobrescrever por um nome genérico de app/domínio aqui.
const labelOf=(r:Row)=>r.review_label||r.context_label;
const pendOf=(r:Row)=>r.soCaptura?0:Math.max(0,Number(r.detected_seconds)-Number(r.confirmed_seconds));
const isoDia=(d:Date)=>[d.getFullYear(),String(d.getMonth()+1).padStart(2,'0'),String(d.getDate()).padStart(2,'0')].join('-');
const somaDias=(day:string,n:number)=>{const d=new Date(`${day}T12:00:00`);d.setDate(d.getDate()+n);return isoDia(d)};
function isoWeek(date:Date){const d=new Date(Date.UTC(date.getFullYear(),date.getMonth(),date.getDate()));const n=d.getUTCDay()||7;d.setUTCDate(d.getUTCDate()+4-n);const y=new Date(Date.UTC(d.getUTCFullYear(),0,1));return Math.ceil(((+d-+y)/86400000+1)/7)}

/* ── Relógio do dia ──
   12 horas em volta do círculo, a partir das 8h (ou antes, se o dia começou
   mais cedo). Azul: tempo em atividade, vindo dos segmentos reais de captura,
   sem distinguir registrado de a revisar (pedido de 23/11/2026). Amarelo:
   pausas de 5 min ou mais dentro da jornada de 8h contada a partir da primeira
   atividade do dia, até agora (em dia passado, até a última atividade). */
const R=140,C=2*Math.PI*R,SPAN=12,JORNADA=8,PAUSA_MIN=5/60;
type Arco={a:number;b:number};
/* Dia da captura V2 não passa por activity_daily: a lista sai dos trechos,
   somando o tempo ativo por contexto. */
type TrechoV2Lista=TrechoV2&{context_label?:string;raw_active_seconds?:number|string};
function linhasDaCapturaV2(v2:TrechoV2Lista[]):Row[]{
 const porContexto=new Map<string,Row>();
 for(const t of v2){
  const x=porContexto.get(t.context_key),seg=Number(t.raw_active_seconds||0);
  if(x){x.detected_seconds+=seg;x.last_seen_at=t.raw_end_at}
  else porContexto.set(t.context_key,{context_key:t.context_key,context_label:t.context_label||t.context_key,review_label:null,app:'',
   detected_seconds:seg,confirmed_seconds:0,first_seen_at:t.raw_start_at,last_seen_at:t.raw_end_at,soCaptura:true});
 }
 return [...porContexto.values()];
}

export function DayDial({day,faixas,emAtividade,loading}:{day:string;faixas:Faixa[];emAtividade:number;loading:boolean}){
 const dayStart=useMemo(()=>new Date(`${day}T00:00:00`).getTime(),[day]);
 const ehHoje=day===localDay();
 /* Dia passado já terminou: não há marcador de agora. */
 const agoraH=ehHoje?(Date.now()-dayStart)/3600000:24;
 const {startH,ativos,pausas}=useMemo(()=>{
  const hourOf=(ms:number)=>(ms-dayStart)/3600000;
  const startH=faixas.length?Math.min(8,Math.floor(hourOf(faixas[0][0]))):8;
  const ativos:Arco[]=[];
  for(const [ini,fimFaixa] of faixas){
   const a=hourOf(ini),b=hourOf(fimFaixa);
   if(b<=a)continue;
   const last=ativos[ativos.length-1];
   // Junta trechos vizinhos (até 2 min de folga) para o SVG ficar leve.
   if(last&&a-last.b<2/60)last.b=Math.max(last.b,b);else ativos.push({a,b});
  }
  const pausas:Arco[]=[];
  if(ativos.length){
   const ini=ativos[0].a,fim=Math.min(ini+JORNADA,ehHoje?agoraH:ativos[ativos.length-1].b);
   let cursor=ini;
   for(const x of [...ativos,{a:fim,b:fim}]){
    const a=cursor,b=Math.min(x.a,fim);
    if(b-a>=PAUSA_MIN)pausas.push({a,b});
    cursor=Math.max(cursor,x.b);
    if(cursor>=fim)break;
   }
  }
  const corta=(xs:Arco[])=>xs.map(x=>({a:Math.max(startH,x.a),b:Math.min(startH+SPAN,x.b)})).filter(x=>x.b>x.a);
  return {startH,ativos:corta(ativos),pausas:corta(pausas)};
 },[faixas,dayStart,agoraH,ehHoje]);
 const semAtividade=pausas.reduce((t,x)=>t+(x.b-x.a)*3600,0);
 const agoraVisivel=ehHoje&&agoraH>=startH&&agoraH<=startH+SPAN;
 const ang=(h:number)=>(h-startH)/SPAN*360;
 const pt=(h:number,r:number)=>{const t=(ang(h)-90)*Math.PI/180;return [180+r*Math.cos(t),180+r*Math.sin(t)]};
 const marcas=[0,3,6,9].map(i=>startH+i);
 const [nx,ny]=pt(agoraH,R);
 /* Dica ao passar o mouse (ou tocar, ou setas do teclado) sobre o anel. */
 const [hora,setHora]=useState<number|null>(null);
 useEffect(()=>setHora(null),[day]);
 const txt=(h:number)=>new Date(dayStart+h*3600000).toLocaleTimeString('pt-BR',{hour:'2-digit',minute:'2-digit'});
 const segundosEntre=(x:Arco)=>segundosDe(faixas.map(([p,q]):Faixa=>[Math.max(p,dayStart+x.a*3600000),Math.min(q,dayStart+x.b*3600000)]).filter(([p,q])=>q>p));
 const dentro=(x:Arco)=>hora!==null&&hora>=x.a&&hora<x.b;
 const ativo=ativos.find(dentro),pausa=ativo?undefined:pausas.find(dentro),trecho=ativo??pausa;
 const futuro=ehHoje&&hora!==null&&hora>agoraH;
 const ponto=hora===null?null:pt(hora,R);
 const dica=hora===null?null:trecho
  ?{titulo:ativo?'Em atividade':'Sem atividade',detalhe:`${txt(trecho.a)} – ${txt(trecho.b)} · ${dur(ativo?segundosEntre(trecho):(trecho.b-trecho.a)*3600)}`}
  :{titulo:futuro?'Ainda não chegou':'Sem captura',detalhe:''};
 function mover(ev:PointerEvent<SVGSVGElement>){
  const q=ev.currentTarget.getBoundingClientRect();
  const x=(ev.clientX-q.left)/q.width*360-180,y=(ev.clientY-q.top)/q.height*360-180,raio=Math.hypot(x,y);
  /* Anel de 16 px com folga, para não exigir mira. */
  if(raio<R-18||raio>R+18){setHora(null);return}
  setHora(startH+((Math.atan2(y,x)*180/Math.PI+90+360)%360)/360*SPAN);
 }
 function teclar(ev:KeyboardEvent<SVGSVGElement>){
  if(ev.key==='Escape'){setHora(null);return}
  if(ev.key!=='ArrowRight'&&ev.key!=='ArrowLeft')return;
  const todos=[...ativos,...pausas].sort((p,q)=>p.a-q.a);
  if(!todos.length)return;
  ev.preventDefault();
  const atual=todos.findIndex(x=>x===trecho),passo=ev.key==='ArrowRight'?1:-1;
  const x=todos[atual<0?(passo>0?0:todos.length-1):(atual+passo+todos.length)%todos.length];
  setHora((x.a+x.b)/2);
 }
 const arco=(x:Arco,i:number,cls:string)=><circle key={cls+i} cx="180" cy="180" r={R} className={cls+(x===trecho?' on':'')}
  strokeDasharray={`${Math.max(1,(x.b-x.a)/SPAN*C)} ${C}`} transform={`rotate(${ang(x.a)-90} 180 180)`}/>;
 const resumo=`Relógio do dia das ${startH}h às ${startH+SPAN}h: ${dur(emAtividade)} em atividade, ${dur(semAtividade)} sem atividade na jornada.`;
 return <div className="o-dial">
  <svg viewBox="0 0 360 360" role="img" aria-label={resumo} tabIndex={0}
   onPointerMove={mover} onPointerDown={mover} onPointerLeave={ev=>{if(ev.pointerType==='mouse')setHora(null)}} onKeyDown={teclar} onBlur={()=>setHora(null)}>
   <circle cx="180" cy="180" r={R} className="o-dial-track"/>
   <circle cx="180" cy="180" r="112" className="o-dial-inner"/>
   <circle cx="180" cy="180" r="166" className="o-dial-outer"/>
   {pausas.map((x,i)=>arco(x,i,'o-dial-idle'))}
   {ativos.map((x,i)=>arco(x,i,'o-dial-arc'))}
   {agoraVisivel&&<><circle cx={nx} cy={ny} r="6" className="o-dial-now"/><circle cx={nx} cy={ny} r="12" className="o-dial-nowring"/></>}
   {ponto&&<circle cx={ponto[0]} cy={ponto[1]} r="4" className="o-dial-cursor"/>}
   {marcas.map((h,i)=>{const [x,y]=pt(h,184);return <text key={h} x={x} y={y+4} textAnchor={i===1?'end':i===3?'start':'middle'} className="o-dial-label">{`${String(h%24).padStart(2,'0')}h`}</text>})}
  </svg>
  {dica&&ponto&&<div className={`o-dial-tip${ativo?' on':pausa?' idle':''}`} role="status" style={{left:`clamp(84px, ${ponto[0]/3.6}%, calc(100% - 84px))`,top:`${ponto[1]/3.6}%`}}>
   <strong>{txt(hora!)}</strong><span>{dica.titulo}</span>{dica.detalhe&&<small>{dica.detalhe}</small>}
  </div>}
  <div className="o-dial-center">
   <span className="o-dial-kicker">{ehHoje?'EM ATIVIDADE HOJE':'EM ATIVIDADE'}</span>
   <strong>{loading?'—':dur(emAtividade)}</strong>
   {!loading&&<span className="o-dial-sub">
    {semAtividade>=60&&<span className="o-dial-idle-text">{dur(semAtividade)} sem atividade</span>}
   </span>}
  </div>
 </div>;
}

export function HomeContent({db,userId,connection,onRefreshConnection,onConnect}:{
 db:SupabaseClient;userId:string;
 connection:Connection|null;checking:boolean;
 onRefreshConnection:()=>void;onConnect:()=>void;
}){
 const [rows,setRows]=useState<Row[]>([]);
 const [faixas,setFaixas]=useState<Faixa[]>([]);
 const [tempos,setTempos]=useState<Tempo[]>([]);
 const [comProjeto,setComProjeto]=useState<Set<string>>(new Set());
 const [erroTotal,setErroTotal]=useState(false);
 /* Cronômetro iniciado ou parado muda o total: recarrega. */
 const [versao,setVersao]=useState(0);
 useEffect(()=>onTimerChanged(()=>setVersao(v=>v+1)),[]);
 const [weekConf,setWeekConf]=useState(0),[weekDays,setWeekDays]=useState(0);
 const [loading,setLoading]=useState(true);
 const [filtro,setFiltro]=useState<Filtro>('todas');
 /* "+ Registrar" troca o relógio do dia pelo cronômetro, na mesma tela.
    Com um cronômetro já em andamento, o Início abre direto nele. */
 const [modo,setModo]=useState<'dia'|'cronometro'>('dia');
 /* null = hoje, para a tela virar o dia sozinha à meia-noite. */
 const [diaEscolhido,setDiaEscolhido]=useState<string|null>(null);
 const hojeISO=localDay(),day=diaEscolhido??hojeISO,ehHoje=day===hojeISO;
 const irPara=(n:number)=>{const d=somaDias(day,n);if(d<=hojeISO)setDiaEscolhido(d===hojeISO?null:d)};

 useEffect(()=>{
  let live=true;
  void db.from('apontamentos').select('id').eq('profile_id',userId).eq('status','em_andamento').limit(1)
   .then(({data})=>{if(live&&data?.length)setModo('cronometro')});
  return()=>{live=false};
 },[db,userId]);

 useEffect(()=>{
  let live=true;
  /* Limpa já: os números do dia anterior não podem aparecer sob a nova data. */
  setLoading(true);setRows([]);setFaixas([]);setTempos([]);setErroTotal(false);setWeekConf(0);setWeekDays(0);
  const nextDay=somaDias(day,1);
  const inicio=new Date(`${day}T00:00:00-03:00`).toISOString(),fim=new Date(`${nextDay}T00:00:00-03:00`).toISOString();
  Promise.all([
   db.from('activity_daily').select('context_key,context_label,review_label,app,detected_seconds,confirmed_seconds,first_seen_at,last_seen_at').eq('profile_id',userId).eq('day',day).order('detected_seconds',{ascending:false}),
   // Semana: total em atividade de cada dia, calculado no banco com a mesma regra do relógio.
   db.rpc('minha_atividade_semana',{p_dia:day}),
   // Trechos reais do dia: captura V2 (só o tempo ativo); sem ela, o minuto a minuto da V1.
   todas<TrechoV2>((de,ate)=>db.from('activity_capture_segments').select('raw_start_at,raw_end_at,raw_active_intervals,raw_active_seconds,context_label,context_key,projeto_id,cliente_id,review_projeto_id,review_cliente_id').eq('profile_id',userId).gte('raw_start_at',inicio).lt('raw_start_at',fim).order('raw_start_at').order('segment_id').range(de,ate)),
   todas<TrechoV1>((de,ate)=>db.from('activity_minute_segments').select('raw_start_at,accounted_seconds,context_key').eq('profile_id',userId).gte('raw_start_at',inicio).lt('raw_start_at',fim).order('raw_start_at').order('context_key').range(de,ate)),
   db.from('apontamentos').select('hora_inicio,hora_fim,status').eq('profile_id',userId).eq('modo','ponto').lt('hora_inicio',fim).or(`hora_fim.is.null,hora_fim.gt.${inicio}`),
   db.from('capture_pauses').select('started_at,ended_at').eq('profile_id',userId).lt('started_at',fim).or(`ended_at.is.null,ended_at.gt.${inicio}`),
   // Contextos revisados com projeto ou cliente: contam como produtivos.
   db.from('activity_capture_splits').select('context_key').eq('profile_id',userId).eq('day',day).or('projeto_id.not.is.null,cliente_id.not.is.null'),
   // Tela de login do Komunic: neutra no termômetro.
   db.from('activity_daily_urls').select('active_seconds').eq('profile_id',userId).eq('day',day).eq('context_key',KOMUNIC).eq('source_url','https://app.komunic.net/login'),
  ]).then(([today,week,v2,v1,cron,pausas,splits,login])=>{
   if(!live)return;
   const diarias=today.error?[]:(today.data||[]) as Row[];
   setRows(diarias.length||!v2?.length?diarias:linhasDaCapturaV2(v2 as TrechoV2Lista[]));
   if(!week.error){const w=(week.data||[]) as {dia:string;segundos:number|string}[];setWeekConf(w.reduce((t,r)=>t+Number(r.segundos),0));setWeekDays(w.filter(r=>Number(r.segundos)>0).length)}
   const trechos={inicio:Date.parse(inicio),fim:Date.parse(fim),agora:Date.now(),v2:v2||[],v1:v1||[],
    cronometros:cron.error?[]:(cron.data||[]) as Cronometro[],pausas:pausas.error?[]:(pausas.data||[]) as PausaAgente[]};
   setFaixas(faixasEmAtividade(trechos));
   setTempos(separarLoginKomunic(tempoPorContexto(trechos),login.error?0:((login.data||[]) as {active_seconds:number|string}[]).reduce((t,x)=>t+Number(x.active_seconds),0)));
   setComProjeto(new Set(splits.error?[]:((splits.data||[]) as {context_key:string}[]).map(x=>x.context_key)));
   setErroTotal(v2===null||v1===null||!!cron.error||!!pausas.error);
   setLoading(false);
  });
  return()=>{live=false};
 },[db,userId,day,versao]);

 /* Total do relógio = soma dos trechos azuis. Sem trecho nenhum (dia antigo, só
    com o agregado), cai para o detectado. */
 const emAtividade=faixas.length?segundosDe(faixas):rows.reduce((t,x)=>t+Number(x.detected_seconds),0);
 /* Lista e contador usam o mesmo corte: até 1 minuto não aparece nem conta. */
 const visiveis=rows.filter(r=>Number(r.detected_seconds)>60);
 const pendRows=visiveis.filter(r=>pendOf(r)>0);
 /* O que importa é a partir de que horas o dia de hoje começou a ser contado,
    não quando o processo do agente subiu — ele costuma ficar dias no ar. A
    primeira captura do dia é esse instante, e já está carregada aqui. */
 const inicioHoje=faixas.length?new Date(faixas[0][0]).toISOString():rows.reduce<string>((menor,r)=>!menor||r.first_seen_at<menor?r.first_seen_at:menor,'');
 const lista=visiveis
  .filter(r=>filtro==='todas'||(filtro==='revisar'?pendOf(r)>0:pendOf(r)===0&&!r.soCaptura))
  .sort((a,b)=>a.first_seen_at.localeCompare(b.first_seen_at));
 const data=new Date(`${day}T12:00:00`);
 const dataLonga=data.toLocaleDateString('pt-BR',{weekday:'short',day:'numeric',month:'long'}).replace('.','');
 const desconectado=connection&&!connection.ok;

 return <div className="o-home">
  {modo==='cronometro'
   ?<section className="o-home-dial" aria-label="Cronômetro">
     <HomeTimer db={db} userId={userId}/>
    </section>
   :<section className="o-home-dial" aria-label="Seu dia">
     <DayDial day={day} faixas={faixas} emAtividade={emAtividade} loading={loading}/>
     {erroTotal&&<p className="o-alert" role="alert">Parte dos dados do dia não carregou; o total pode estar incompleto.</p>}
     <div className="o-chips">
      <span className="o-chip">Começou às <b>{loading?'—':inicioHoje?hhmm(inicioHoje):'—'}</b></span>
      <span className="o-chip">Semana <b>{weekConf>0?dur(weekConf):'—'}</b></span>
      <span className="o-chip">Dias com atividade <b>{weekDays||'—'}</b></span>
      {!loading&&!erroTotal&&<ProductivityMeter db={db} userId={userId} day={day} tempos={tempos} comProjeto={comProjeto}/>}
     </div>
    </section>}

  <section className="d-card o-daypanel" aria-label="Atividades do dia">
   <header className="o-daypanel-head">
    <div>
    <span className="o-kicker">{`Semana ${isoWeek(data)}`}{pendRows.length>0?` · ${pendRows.length} para revisar`:''}</span>
    <h1>{dataLonga.charAt(0).toLocaleUpperCase('pt-BR')+dataLonga.slice(1)}</h1>
    </div>
    <div className="o-daynav">
     <button type="button" onClick={()=>irPara(-1)} aria-label="Dia anterior" title="Dia anterior"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="m15 5-7 7 7 7"/></svg></button>
     <button type="button" onClick={()=>irPara(1)} disabled={ehHoje} aria-label="Próximo dia" title="Próximo dia"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="m9 5 7 7-7 7"/></svg></button>
    </div>
   </header>
   <div className="o-daypanel-filters">
    <div className="o-seg" role="group" aria-label="Filtrar atividades">
     {([['todas','Todas'],['revisar','Revisar'],['confirmadas','Confirmadas']] as [Filtro,string][]).map(([f,l])=>
      <button key={f} type="button" className={filtro===f?'on':''} aria-pressed={filtro===f} onClick={()=>setFiltro(f)}>{l}</button>)}
    </div>
    <span className="o-count">{loading?'…':`${lista.length} ${lista.length===1?'item':'itens'}`}</span>
   </div>
   {desconectado&&<p className="o-alert">O agente local está desconectado. <button type="button" onClick={connection.privacyConsent?onRefreshConnection:onConnect}>{connection.privacyConsent?'Tentar reconectar':'Autorizar conexão'}</button></p>}
   <ul className="o-tasks">
    {loading
     ?<li className="o-empty">Carregando suas atividades…</li>
     :lista.length===0
     ?<li className="o-empty">{rows.length===0?!ehHoje?'Nenhuma atividade detectada neste dia.':'Nenhuma atividade detectada hoje. Abra sites ou ferramentas para iniciar a coleta.':filtro==='revisar'?'Nada para revisar. Tudo em dia.':'Nenhuma atividade neste filtro.'}</li>
     :lista.map(r=>{
       const pend=pendOf(r)>0;
       return <li key={r.context_key} className="o-task">
        <i className="o-dot" aria-hidden="true"/>
        <div className="o-task-body">
         <b title={labelOf(r)}>{labelOf(r)}</b>
         <small>{hhmm(r.first_seen_at)}{r.app?` · ${r.app}`:''} · {dur(Number(r.detected_seconds))}</small>
        </div>
        {pend&&<Link to="/registros" className="o-review" aria-label={`Revisar ${labelOf(r)}`}>Revisar</Link>}
       </li>;
      })}
   </ul>
   <footer className="o-daypanel-foot">
    <Link to="/relatorios" state={{day}} className="d-link">Abrir meu dia</Link>
    {modo==='dia'
     ?<button type="button" className="d-btn" onClick={()=>setModo('cronometro')}>+ Registrar</button>
     :<button type="button" className="d-btn ghost" onClick={()=>setModo('dia')}>Ver relógio do dia</button>}
   </footer>
  </section>

 </div>;
}
