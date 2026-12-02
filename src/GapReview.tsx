import {useEffect, useState} from 'react';
import type {SupabaseClient} from '@supabase/supabase-js';
import {getCollectionGaps, isExtension} from './extension';
import type {CollectionGap, GapSummary} from './extension';

type Project={id:string;nome:string};
const clock=(value:string)=>new Date(value).toLocaleTimeString('pt-BR',{hour:'2-digit',minute:'2-digit'});
const empty:GapSummary={collection_state:'unavailable',observed_seconds:0,active_seconds:0,gaps:[]};

export function GapReview({db,userId,day,onChanged}:{db:SupabaseClient;userId:string;day:string;onChanged:()=>void}) {
 const [summary,setSummary]=useState<GapSummary>(empty);
 const [reload,setReload]=useState(0);
 const [projects,setProjects]=useState<Project[]>([]);
 const [saved,setSaved]=useState<string[]>([]);
 const [selected,setSelected]=useState('');
 const [minutes,setMinutes]=useState('30');
 const [activity,setActivity]=useState('');
 const [projectId,setProjectId]=useState('');
 const [saving,setSaving]=useState(false);
 const [message,setMessage]=useState('');
 useEffect(()=>{
  let live=true;
  setSummary(empty);setSelected('');setMessage('');
  if(!isExtension)return ()=>{live=false};
  Promise.all([
   getCollectionGaps(day),
   db.from('projetos').select('id,nome').eq('status','em_andamento').order('nome'),
   db.from('apontamentos').select('source_gap_id').eq('profile_id',userId).eq('data',day).not('source_gap_id','is',null)
  ]).then(([gaps,available,confirmed])=>{
   if(!live)return;
   setSummary(gaps);
   if(!available.error)setProjects(available.data||[]);
   if(!confirmed.error)setSaved((confirmed.data||[]).map(item=>item.source_gap_id).filter(Boolean));
  }).catch(()=>{if(live)setSummary(empty)});
  return ()=>{live=false};
 },[db,userId,day,reload]);
 if(!isExtension)return <p className="gap-note">Para conferir a coleta deste computador, abra este dia pela extensão instalada.</p>;
 const begin=(gap:CollectionGap)=>{
  setSelected(gap.id);setProjectId('');setActivity('');setMessage('');
  setMinutes(String(Math.min(Math.ceil(gap.seconds/60),gap.suggestion?.minutes||30)));
 };
 const confirm=async(gap:CollectionGap)=>{
  const duration=Number(minutes),limit=Math.ceil(gap.seconds/60);
  if(!Number.isInteger(duration)||duration<1||duration>limit||!activity.trim())return;
  setSaving(true);setMessage('');
  const {error}=await db.rpc('create_gap_activity',{
   p_day:day,p_minutes:duration,p_projeto_id:projectId||null,
   p_atividade:activity.trim(),p_gap_id:gap.id
  });
  setSaving(false);
  if(error){setMessage('Não foi possível registrar. Confira os dados e tente novamente.');return}
  setSaved(value=>[...value,gap.id]);setSelected('');
  setMessage('Período revisado e registrado.');onChanged();
 };
 return <section className="gap-review" aria-label="Integridade da coleta">
  <h3>Integridade da coleta</h3><button type="button" className="review-btn" onClick={()=>setReload(value=>value+1)}>Atualizar coleta</button>
  {summary.collection_state==='unavailable'
   ? <p role="status">Não foi possível verificar a coleta local. Confira se o agente está funcionando.</p>
   : summary.gaps.length===0
    ? summary.collection_state==='incomplete'
      ? <p role="alert">Coleta incompleta: o último registro foi às {summary.last_observed_at?clock(summary.last_observed_at):'horário desconhecido'}. O restante do dia não foi verificado pelo agente.</p>
      : <p role="status">Nenhuma lacuna detectada nos registros disponíveis deste dia.</p>
    : <p role="alert">Coleta incompleta: {summary.gaps.length} {summary.gaps.length===1?'período':'períodos'} sem observação. Confira antes de registrar qualquer tempo.</p>}
  {summary.gaps.map(gap=>{
   const limit=Math.ceil(gap.seconds/60),done=saved.includes(gap.id);
   const invalid=!Number.isInteger(Number(minutes))||Number(minutes)<1||Number(minutes)>limit;
   return <article className="gap-item" key={gap.id}>
    <div><strong>{clock(gap.started_at)}–{clock(gap.ended_at)}</strong><span> · {limit} min sem coleta</span></div>
    {done?<p>Revisado e registrado.</p>:<>
     {gap.suggestion?<p>Referência do ActivityWatch: até {gap.suggestion.minutes} min
      {gap.suggestion.contexts.length>0?<> em {gap.suggestion.contexts.join(', ')}</>:null}. Confirme o que foi trabalho.</p>
      :<p>Sem histórico auxiliar disponível. Se você trabalhou nesse período, informe a atividade.</p>}
     {selected===gap.id?<div className="gap-form">
      <label>Minutos trabalhados<input type="number" min="1" max={limit} value={minutes} onChange={event=>setMinutes(event.target.value)}/></label>
      <label>Projeto ou cliente<select value={projectId} onChange={event=>setProjectId(event.target.value)}>
       <option value="">Atividade interna, sem projeto</option>{projects.map(project=><option key={project.id} value={project.id}>{project.nome}</option>)}
      </select></label>
      <label>O que você fez?<input maxLength={160} value={activity} onChange={event=>setActivity(event.target.value)}/></label>
      {invalid&&<p role="alert">Informe de 1 a {limit} minutos dentro do período sem coleta.</p>}
      <div><button disabled={saving||invalid||!activity.trim()} onClick={()=>confirm(gap)}>{saving?'Salvando…':'Confirmar apontamento'}</button>
       <button type="button" disabled={saving} onClick={()=>setSelected('')}>Cancelar</button></div>
     </div>:<button className="review-btn" onClick={()=>begin(gap)}>Revisar período</button>}
    </>}
   </article>;
  })}
  {message&&<p role="status" className="inline-message">{message}</p>}
 </section>;
}

