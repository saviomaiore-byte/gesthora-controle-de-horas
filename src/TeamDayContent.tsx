import {useEffect,useMemo,useState} from 'react';
import type {SupabaseClient} from '@supabase/supabase-js';
import {DayDial} from './HomeContent';
import {faixasEmAtividade,segundosDe,type Faixa,type SegV1,type SegV2,type Cronometro,type PausaAgente} from './activityTotal';

/* Equipe › pessoa (02/12/2026): o dia da pessoa no formato do Início — relógio
   com o total em atividade e a lista do dia —, só para consulta. No lugar de
   "Revisar", cada atividade mostra o tempo total dela. Os dados vêm de
   equipe_dia (gestor ou admin da mesma empresa). */

type Atividade={context_key:string;context_label:string;review_label:string|null;app:string|null;
 detected_seconds:number;confirmed_seconds:number;first_seen_at:string};
type SegV2Dia=SegV2&{context_key:string;context_label:string;raw_active_seconds:number};
type Dia={atividades:Atividade[];segmentos_v2:SegV2Dia[];segmentos_v1:SegV1[];cronometros:Cronometro[];pausas:PausaAgente[];
 semana_atividade:{day:string;segundos:number|string}[]};
type Item={chave:string;rotulo:string;app:string;inicio:string;segundos:number;pendente:boolean};
type Filtro='todas'|'pendentes'|'confirmadas';

const isoDia=(d:Date)=>[d.getFullYear(),String(d.getMonth()+1).padStart(2,'0'),String(d.getDate()).padStart(2,'0')].join('-');
const hoje=()=>isoDia(new Date());
const somaDias=(day:string,n:number)=>{const d=new Date(`${day}T12:00:00`);d.setDate(d.getDate()+n);return isoDia(d)};
const dur=(s:number)=>{const m=Math.floor(s/60),h=Math.floor(m/60);return h?`${h}h ${String(m%60).padStart(2,'0')}`:`${m}min`};
const hhmm=(iso:string)=>new Date(iso).toLocaleTimeString('pt-BR',{hour:'2-digit',minute:'2-digit'});
function isoWeek(date:Date){const d=new Date(Date.UTC(date.getFullYear(),date.getMonth(),date.getDate()));const n=d.getUTCDay()||7;d.setUTCDate(d.getUTCDate()+4-n);const y=new Date(Date.UTC(d.getUTCFullYear(),0,1));return Math.ceil(((+d-+y)/86400000+1)/7)}

/* Dia da captura V2 não passa por activity_daily: a lista sai dos próprios
   trechos, somando o tempo ativo por contexto. */
function itensDoDia(d:Dia):Item[]{
 if(d.atividades.length)return d.atividades.filter(a=>Number(a.detected_seconds)>60).map(a=>({
  chave:a.context_key,rotulo:a.review_label||a.context_label,app:a.app||'',inicio:a.first_seen_at,
  segundos:Number(a.detected_seconds),pendente:Number(a.detected_seconds)-Number(a.confirmed_seconds)>0}));
 const porContexto=new Map<string,Item>();
 for(const s of d.segmentos_v2){
  const x=porContexto.get(s.context_key);
  if(x)x.segundos+=Number(s.raw_active_seconds);
  else porContexto.set(s.context_key,{chave:s.context_key,rotulo:s.context_label,app:'',inicio:s.raw_start_at,segundos:Number(s.raw_active_seconds),pendente:false});
 }
 return [...porContexto.values()].filter(x=>x.segundos>60);
}

export function TeamDayContent({db,pessoaId}:{db:SupabaseClient;pessoaId:string}){
 const [escolhido,setEscolhido]=useState<string|null>(null);
 const dataHoje=hoje(),day=escolhido??dataHoje,ehHoje=day===dataHoje;
 const [dados,setDados]=useState<Dia|null>(null);
 const [erro,setErro]=useState('');
 const [filtro,setFiltro]=useState<Filtro>('todas');

 useEffect(()=>{
  let vivo=true;
  setDados(null);setErro('');
  void db.rpc('equipe_dia',{p_profile:pessoaId,p_dia:day}).then(({data,error})=>{
   if(!vivo)return;
   if(error){setErro(error.message);return}
   setDados(data as Dia);
  });
  return()=>{vivo=false};
 },[db,pessoaId,day]);

 const faixas=useMemo<Faixa[]>(()=>{
  if(!dados)return [];
  const inicio=new Date(`${day}T00:00:00`).getTime();
  return faixasEmAtividade({inicio,fim:new Date(`${somaDias(day,1)}T00:00:00`).getTime(),agora:Date.now(),
   v2:dados.segmentos_v2,v1:dados.segmentos_v1,cronometros:dados.cronometros,pausas:dados.pausas});
 },[dados,day]);
 const itens=useMemo(()=>dados?itensDoDia(dados).sort((a,b)=>a.inicio.localeCompare(b.inicio)):[],[dados]);
 const carregando=!dados&&!erro;
 const emAtividade=faixas.length?segundosDe(faixas):itens.reduce((t,x)=>t+x.segundos,0);
 /* Semana: total em atividade de cada dia, calculado no banco com a mesma regra do relógio. */
 const semana=(dados?.semana_atividade||[]).reduce((t,x)=>t+Number(x.segundos),0);
 const diasSemana=(dados?.semana_atividade||[]).filter(x=>Number(x.segundos)>0).length;
 const comeco=faixas.length?new Date(faixas[0][0]).toISOString():itens[0]?.inicio;
 const lista=itens.filter(x=>filtro==='todas'||(filtro==='pendentes'?x.pendente:!x.pendente));
 const pendentes=itens.filter(x=>x.pendente).length;
 const data=new Date(`${day}T12:00:00`);
 const dataLonga=data.toLocaleDateString('pt-BR',{weekday:'short',day:'numeric',month:'long'}).replace('.','');
 const irPara=(n:number)=>{const d=somaDias(day,n);if(d<=dataHoje){setEscolhido(d===dataHoje?null:d);setFiltro('todas')}};

 return <div className="o-home o-home-embed">
  <section className="o-home-dial" aria-label="Dia da pessoa">
   <DayDial day={day} faixas={faixas} emAtividade={emAtividade} loading={carregando}/>
   {erro&&<p className="o-alert" role="alert">Não foi possível carregar este dia: {erro}</p>}
   <div className="o-chips">
    <span className="o-chip">Começou às <b>{carregando?'—':comeco?hhmm(comeco):'—'}</b></span>
    <span className="o-chip">Semana <b>{semana>0?dur(semana):'—'}</b></span>
    <span className="o-chip">Dias com atividade <b>{diasSemana||'—'}</b></span>
   </div>
  </section>

  <section className="d-card o-daypanel" aria-label="Atividades do dia">
   <header className="o-daypanel-head">
    <div>
     <span className="o-kicker">{`Semana ${isoWeek(data)}`}{pendentes>0?` · ${pendentes} pendentes`:''}</span>
     <h1>{dataLonga.charAt(0).toLocaleUpperCase('pt-BR')+dataLonga.slice(1)}</h1>
    </div>
    <div className="o-daynav">
     <button type="button" onClick={()=>irPara(-1)} aria-label="Dia anterior" title="Dia anterior"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="m15 5-7 7 7 7"/></svg></button>
     <button type="button" onClick={()=>irPara(1)} disabled={ehHoje} aria-label="Próximo dia" title="Próximo dia"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="m9 5 7 7-7 7"/></svg></button>
    </div>
   </header>
   <div className="o-daypanel-filters">
    <div className="o-seg" role="group" aria-label="Filtrar atividades">
     {([['todas','Todas'],['pendentes','Pendentes'],['confirmadas','Confirmadas']] as [Filtro,string][]).map(([f,l])=>
      <button key={f} type="button" className={filtro===f?'on':''} aria-pressed={filtro===f} onClick={()=>setFiltro(f)}>{l}</button>)}
    </div>
    <span className="o-count">{carregando?'…':`${lista.length} ${lista.length===1?'item':'itens'}`}</span>
   </div>
   <ul className="o-tasks">
    {carregando
     ?<li className="o-empty">Carregando as atividades…</li>
     :lista.length===0
     ?<li className="o-empty">{itens.length===0?'Nenhuma atividade detectada neste dia.':'Nenhuma atividade neste filtro.'}</li>
     :lista.map(x=><li key={x.chave} className="o-task">
       <i className="o-dot" aria-hidden="true"/>
       <div className="o-task-body">
        <b title={x.rotulo}>{x.rotulo}</b>
        <small>{hhmm(x.inicio)}{x.app?` · ${x.app}`:''}</small>
       </div>
       <span className="o-total" aria-label={`Tempo total: ${dur(x.segundos)}`}>{dur(x.segundos)}</span>
      </li>)}
   </ul>
  </section>
 </div>;
}
