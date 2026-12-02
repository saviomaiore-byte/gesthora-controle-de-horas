import {useEffect,useMemo,useState} from 'react';
import {choosePassiveOverlap,getPassiveOverlaps,type PassiveOverlap} from './extension';
import {groupPassiveOverlaps,isReviewableOverlapGroup,type PassiveOverlapGroup} from './passiveReviewGroups';

type Choice='foreground'|'media';
const clock=(value:string,seconds=false)=>new Date(value).toLocaleTimeString('pt-BR',{
 hour:'2-digit',minute:'2-digit',...(seconds?{second:'2-digit'}:{})
});
const duration=(value:number)=>{
 const seconds=Math.max(1,Math.round(value));
 if(seconds<60)return `${seconds} s`;
 const minutes=Math.floor(seconds/60),remainder=seconds%60;
 return `${minutes} min${remainder?` ${remainder} s`:''}`;
};
const timeRange=(group:PassiveOverlapGroup)=>{
 const short=Date.parse(group.ended_at)-Date.parse(group.started_at)<60000;
 return `${clock(group.started_at,short)}–${clock(group.ended_at,short)}`;
};

export function PassiveReview({day,onChanged}:{day:string;onChanged?:()=>void}){
 const [periods,setPeriods]=useState<PassiveOverlap[]>([]);
 const [selected,setSelected]=useState<Record<string,Choice>>({});
 const [busy,setBusy]=useState<string|null>(null);
 const [message,setMessage]=useState('');
 const groups=useMemo(()=>groupPassiveOverlaps(periods).filter(isReviewableOverlapGroup),[periods]);
 useEffect(()=>{
  let live=true;
  let refreshing=false;
  setPeriods([]);setSelected({});setMessage('');
  const refresh=async()=>{
   if(refreshing)return;
   refreshing=true;
   try{
    let rows=await getPassiveOverlaps(day);
    if(!live)return;
    // Agents before 0.1.9 still return short fragments. Keep their foreground
    // time after the session has been quiet, instead of hiding it indefinitely.
    const legacy=groupPassiveOverlaps(rows).filter(group=>
     !group.media_session&&!isReviewableOverlapGroup(group)&&
     Date.now()-Date.parse(group.ended_at)>10*60*1000);
    let resolved=false;
    for(const group of legacy){
     for(const id of group.ids){
      if(!live)break;
      if(await choosePassiveOverlap(day,id,'foreground'))resolved=true;
     }
    }
    if(resolved){rows=await getPassiveOverlaps(day);onChanged?.()}
    if(live)setPeriods(rows);
   }finally{refreshing=false}
  };
  refresh();
  const timer=setInterval(refresh,30000);
  return ()=>{live=false;clearInterval(timer)};
 },[day]);
 const confirm=async(group:PassiveOverlapGroup)=>{
  const choice=selected[group.key];
  if(!choice)return;
  setBusy(group.key);setMessage('');
  let completed=0;
  for(const id of group.ids){
   if(!await choosePassiveOverlap(day,id,choice))break;
   completed++;
  }
  setBusy(null);
  const fresh=await getPassiveOverlaps(day);
  setPeriods(fresh);
  if(completed===group.ids.length){
   setMessage('Escolha salva. O tempo seguirá para a revisão dos apontamentos.');
   onChanged?.();
   setTimeout(()=>onChanged?.(),8000);
  }else setMessage('Não foi possível concluir todo o período. Os trechos restantes continuam pendentes; tente novamente.');
 };
 if(groups.length===0&&!message)return null;
 return <section className="passive-review" aria-label="Tempo com atividades simultâneas">
  <div className="passive-review-heading">
   <div><h3>Tempo para decidir</h3><p>Escolha apenas para períodos simultâneos de 5 minutos ou mais. Os menores ficam com o trabalho no computador.</p></div>
   {groups.length>0&&<span className="passive-review-count">{groups.length} {groups.length===1?'período':'períodos'}</span>}
  </div>
  {groups.map(group=><article key={group.key} className="passive-choice">
   <div className="passive-choice-meta">
    <strong>{timeRange(group)}</strong><span>{duration(group.seconds)} para atribuir</span>
   </div>
   <div className="passive-choice-main">
    <fieldset className="passive-choice-options" disabled={busy!==null}>
     <legend>Onde contar este tempo?</legend>
     <label className={selected[group.key]==='media'?'is-selected':''}>
      <input type="radio" name={`passive-${group.key}`} checked={selected[group.key]==='media'} onChange={()=>setSelected(current=>({...current,[group.key]:'media'}))}/>
      <span><b>{group.media_kind==='meeting'?'Reunião':'Vídeo em reprodução'}</b><small title={group.media_title}>{group.media_title}</small></span>
     </label>
     <label className={selected[group.key]==='foreground'?'is-selected':''}>
      <input type="radio" name={`passive-${group.key}`} checked={selected[group.key]==='foreground'} onChange={()=>setSelected(current=>({...current,[group.key]:'foreground'}))}/>
      <span><b>Trabalho no computador</b><small title={group.foregrounds.join(' · ')}>{group.foregrounds.slice(0,2).join(' · ')}{group.foregrounds.length>2?` · +${group.foregrounds.length-2} janelas`:''}</small></span>
     </label>
    </fieldset>
    <button className="passive-choice-confirm" type="button" disabled={!selected[group.key]||busy!==null} onClick={()=>confirm(group)}>{busy===group.key?'Salvando…':'Confirmar escolha'}</button>
   </div>
  </article>)}
  {message&&<p className="passive-review-message" role="status">{message}</p>}
 </section>;
}
