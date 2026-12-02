import {useEffect,useState} from 'react';
import type {SupabaseClient} from '@supabase/supabase-js';

type Row={context_key:string;context_label:string;review_label:string|null;detected_seconds:number;confirmed_seconds:number};
type Summary={title:string;total:number;confirmed:number;top:string;topSeconds:number;items:number};
type Archived={month_start:string;detected_seconds:number;confirmed_seconds:number;context_count:number;top_context_label:string;top_context_seconds:number};
const iso=(date:Date)=>date.getFullYear()+'-'+String(date.getMonth()+1).padStart(2,'0')+'-'+String(date.getDate()).padStart(2,'0');
const duration=(seconds:number)=>{const minutes=Math.floor(Number(seconds)/60),hours=Math.floor(minutes/60);return hours?`${hours}h ${minutes%60}min`:minutes?`${minutes}min`:'<1min'};
const monthName=(value:string)=>{const text=new Date(value+'T12:00:00').toLocaleDateString('pt-BR',{month:'long',year:'numeric'});return text.charAt(0).toUpperCase()+text.slice(1)};
function monday(date:Date){const copy=new Date(date);const day=(copy.getDay()+6)%7;copy.setDate(copy.getDate()-day);return copy}
function completedWeek(today:Date){
 const day=today.getDay(),afterFridayClose=day===5&&(today.getHours()>17||(today.getHours()===17&&today.getMinutes()>=40));
 if(!afterFridayClose&&day!==6&&day!==0)return null;
 const end=new Date(today);
 if(day===6)end.setDate(end.getDate()-1);
 if(day===0)end.setDate(end.getDate()-2);
 return{start:monday(end),end};
}
function summarize(title:string,rows:Row[]):Summary{const groups=new Map<string,{label:string;seconds:number}>();let total=0,confirmed=0;for(const row of rows){const seconds=Number(row.detected_seconds)||0;total+=seconds;confirmed+=Number(row.confirmed_seconds)||0;const old=groups.get(row.context_key);groups.set(row.context_key,{label:row.review_label||row.context_label,seconds:(old?.seconds||0)+seconds})}const top=[...groups.values()].sort((a,b)=>b.seconds-a.seconds)[0];return{title,total,confirmed,top:top?.label||'Sem atividade',topSeconds:top?.seconds||0,items:groups.size}}
export default function PeriodSummary({db,userId}:{db:SupabaseClient;userId:string}){
 const [summaries,setSummaries]=useState<Summary[]>([]),[history,setHistory]=useState<Archived[]>([]),[error,setError]=useState('');
 useEffect(()=>{let live=true;const today=new Date(),tomorrow=new Date(today);tomorrow.setDate(today.getDate()+1);const periods:{title:string;start:Date;end:Date}[]=[];const week=completedWeek(today);if(week)periods.push({title:'Resumo da semana',...week});const monthEnded=tomorrow.getMonth()!==today.getMonth()&&(today.getHours()>17||(today.getHours()===17&&today.getMinutes()>=40));if(monthEnded)periods.push({title:'Resumo do mês',start:new Date(today.getFullYear(),today.getMonth(),1),end:today});Promise.all([
  Promise.all(periods.map(async period=>{const {data,error:e}=await db.from('activity_daily').select('context_key,context_label,review_label,detected_seconds,confirmed_seconds').eq('profile_id',userId).gte('day',iso(period.start)).lte('day',iso(period.end));if(e)throw e;return summarize(period.title,(data||[]) as Row[])})),
  db.from('activity_monthly_summaries').select('month_start,detected_seconds,confirmed_seconds,context_count,top_context_label,top_context_seconds').eq('profile_id',userId).order('month_start',{ascending:false}).limit(6)
 ]).then(([current,archived])=>{if(!live)return;if(archived.error)throw archived.error;setSummaries(current);setHistory((archived.data||[]) as Archived[])}).catch(e=>{if(live)setError(e.message||'Não foi possível carregar os resumos.')});return()=>{live=false}},[db,userId]);
 if(!summaries.length&&!history.length&&!error)return null;
 return <section className="period-summary"><div className="section-head"><div><span className="eyebrow">FECHAMENTO DO PERÍODO</span><h2>Seu tempo em perspectiva</h2><p>Os meses encerrados permanecem disponíveis mesmo após a limpeza dos detalhes.</p></div></div>{error&&<p role="alert" className="inline-message">{error}</p>}{summaries.length>0&&<div className="period-summary-grid">{summaries.map(summary=><article key={summary.title}><small>{summary.title}</small><strong>{duration(summary.total)}</strong><span>Registrado: {duration(summary.confirmed)}</span><b>Mais usado: {summary.top}</b><span>{duration(summary.topSeconds)} · {summary.items} ferramentas e sites</span></article>)}</div>}{history.length>0&&<><h3 className="period-history-title">Histórico mensal</h3><div className="period-summary-grid period-history">{history.map(month=><article key={month.month_start}><small>{monthName(month.month_start)}</small><strong>{duration(month.detected_seconds)}</strong><span>Registrado: {duration(month.confirmed_seconds)}</span><b>Mais usado: {month.top_context_label}</b><span>{duration(month.top_context_seconds)} · {month.context_count} ferramentas e sites</span></article>)}</div></>}</section>;
}
