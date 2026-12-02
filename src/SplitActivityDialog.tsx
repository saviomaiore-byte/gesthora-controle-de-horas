import {useEffect, useRef, useState} from 'react';
import type {SupabaseClient} from '@supabase/supabase-js';
import type {Activity,V2Pending} from './ReviewSuggestions';

export type Project={id:string;nome:string};
export type Client={id:string;nome:string};
export type Empresa={id:string;nome:string};
export const duration=(seconds:number)=>{const minutes=Math.floor(seconds/60),hours=Math.floor(minutes/60);return hours?`${hours}h ${minutes%60}min`:minutes?`${minutes}min`:'<1min'};
export const timeInput=(value:string)=>{const date=new Date(value);return `${String(date.getHours()).padStart(2,'0')}:${String(date.getMinutes()).padStart(2,'0')}`};
export const timeStamp=(day:string,time:string)=>time?new Date(`${day}T${time}`).toISOString():null;
export const pendingSeconds=(row:Activity)=>Math.max(0,Number(row.detected_seconds)-Number(row.confirmed_seconds));
// context_label já é o rótulo mais específico disponível (título da conversa,
// nome do documento, pasta do VS Code, título da aba) — calculado no servidor.
// Não sobrescrever por um nome genérico de app/domínio aqui.
export const labelFor=(row:Activity)=>row.review_label||row.context_label;
type DestinoType='projeto'|'cliente'|'empresa'|'nenhum';

/* Um só diálogo para dividir tempo, qualquer que seja a origem: um registro da
   coleta V1 (row, confirmado ou ainda pendente) ou uma atividade ainda pendente
   da captura automática de projeto (bucket). O que muda é a RPC e quais campos
   fazem sentido — o resto da tela é igual nos três casos. */
export function SplitActivityDialog({db,row,bucket,day,projects,clients,empresas,onClose,onSaved,pending=false}:{
 db:SupabaseClient;row?:Activity;bucket?:V2Pending;day?:string;
 projects:Project[];clients:Client[];empresas:Empresa[];
 onClose:()=>void;onSaved:()=>void;pending?:boolean}){
 const totalSeconds=bucket?Math.max(0,Number(bucket.accounted_seconds)||0)
  :pending?pendingSeconds(row!):Math.max(0,Math.floor(Number(row!.confirmed_seconds)||0));
 const heading=bucket?bucket.review_label:labelFor(row!);
 /* Janela de horário só existe na coleta V1: no V2 o tempo vem de intervalos
    reais recortados pela RPC, então não há o que escolher aqui. */
 const temJanela=pending&&!bucket;
 const [hours,setHours]=useState('0'),[minutes,setMinutes]=useState('0');
 const [targetDate,setTargetDate]=useState(row?.day||day||'');
 const [startTime,setStartTime]=useState(row?timeInput(row.first_seen_at):'');
 const [endTime,setEndTime]=useState(row?timeInput(row.last_seen_at):'');
 const [title,setTitle]=useState(''),[detail,setDetail]=useState('');
 const [projectId,setProjectId]=useState(''),[clientId,setClientId]=useState(''),[empresaId,setEmpresaId]=useState('');
 const [saving,setSaving]=useState(false),[error,setError]=useState('');
 const requestId=useRef(crypto.randomUUID());
 const subtractSeconds=Math.max(0,(Number(hours)||0)*3600+(Number(minutes)||0)*60);
 const remainingSeconds=totalSeconds-subtractSeconds;
 // Projeto, cliente e empresa são independentes — dá pra combinar. Num bucket
 // V2 precisa escolher ao menos um; fora dele, nenhum escolhido é válido (Interno).
 const semDestino=!!bucket&&!projectId&&!clientId&&!empresaId;
 async function save(){
  if(saving)return;
  if(!title.trim()){setError('Informe o nome da nova atividade.');return}
  if(subtractSeconds<=0||remainingSeconds<0){setError(bucket?'Informe um tempo positivo que não ultrapasse o tempo pendente.':'Informe um tempo positivo que não ultrapasse o total confirmado.');return}
  if(semDestino){setError('Escolha projeto, cliente ou empresa para a parte separada.');return}
  if(bucket){
   setSaving(true);setError('');
   const {data:entryId,error:saveError}=await db.rpc('split_v2_pending_activity',{
    p_bucket_id:bucket.id,p_seconds:subtractSeconds,p_title:title.trim(),
    p_projeto_id:projectId||null,
    p_cliente_id:clientId||null,
    p_empresa_id:empresaId||null
   });
   if(saveError){setSaving(false);setError(saveError.message||'Não foi possível dividir o tempo. Tente novamente.');return}
   /* A RPC monta o apontamento a partir dos segmentos e não recebe descrição;
      ela é gravada depois, direto no registro que acabou de nascer. */
   if(detail.trim()&&entryId){
    const {error:detailError}=await db.from('apontamentos').update({detalhe:detail.trim()}).eq('id',entryId);
    if(detailError){setSaving(false);setError('Tempo dividido, mas a descrição não foi salva: '+detailError.message);return}
   }
   setSaving(false);onSaved();return;
  }
  setSaving(true);setError('');
  const splitParams={
   p_day:row!.day,p_context_key:row!.context_key,p_request_id:requestId.current,
   p_title:title.trim(),p_detail:detail.trim()||null,p_seconds:subtractSeconds,
   p_projeto_id:projectId||null,
   p_cliente_id:clientId||null,
   p_empresa_id:empresaId||null,
   ...(pending?{p_target_day:targetDate,p_inicio:timeStamp(targetDate,startTime),p_fim:timeStamp(targetDate,endTime)}:{})
  };
  const {error:saveError}=await db.rpc(pending?'split_pending_daily_activity':'split_confirmed_daily_activity',splitParams);
  setSaving(false);
  if(saveError){setError(saveError.message||'Não foi possível dividir o registro. Tente novamente.');return}
  onSaved();
 }
 return <>
  <div className="rg-scrim show" onMouseDown={onClose}/>
  <aside className="rg-drawer show" role="dialog" aria-modal="true" aria-labelledby="split-activity-title">
   <div className="rg-drawer-head"><div className="d-eyebrow">DIVIDIR REGISTRO</div><h3 id="split-activity-title">{heading}</h3></div>
   <div className="rg-form">
    <div className="rg-form-fields">
     <p className="rg-form-note">{duration(totalSeconds)} {pending?'pendentes':'confirmados'}. O tempo informado será separado em um novo apontamento. O restante continua {bucket?'pendente nesta atividade':'neste registro'}.</p>
     <label className="rg-fl"><span>Nome da nova atividade</span>
      <input className="rg-in" autoFocus type="text" maxLength={160} value={title} onChange={event=>setTitle(event.target.value)} placeholder="Ex.: Monithora — ajustes no painel"/>
     </label>
     <div className="rg-form-row">
      <label className="rg-fl"><span>Horas a subtrair</span><input className="rg-in" type="number" min="0" step="1" value={hours} onChange={event=>setHours(event.target.value)}/></label>
      <label className="rg-fl"><span>Minutos</span><input className="rg-in" type="number" min="0" max="59" step="1" value={minutes} onChange={event=>setMinutes(event.target.value)}/></label>
     </div>
     {temJanela&&<div className="rg-form-row three">
      <label className="rg-fl"><span>Data</span><input className="rg-in" type="date" value={targetDate} onChange={event=>setTargetDate(event.target.value)}/></label>
      <label className="rg-fl"><span>Início</span><input className="rg-in" type="time" value={startTime} onChange={event=>setStartTime(event.target.value)}/></label>
      <label className="rg-fl"><span>Fim</span><input className="rg-in" type="time" value={endTime} onChange={event=>setEndTime(event.target.value)}/></label>
     </div>}
     <div className="split-time-summary"><span>{pending?'Tempo pendente':'Total confirmado'}: <b>{duration(totalSeconds)}</b></span><span>Novo registro: <b>{duration(subtractSeconds)}</b></span><span>Restante: <b>{duration(Math.max(0,remainingSeconds))}</b></span></div>
     <label className="rg-fl"><span>Projeto</span>
      <select className="rg-in" value={projectId} onChange={event=>setProjectId(event.target.value)}>
       <option value="">{bucket?'Selecione um projeto':'—'}</option>
       {projects.map(project=><option key={project.id} value={project.id}>{project.nome}</option>)}
      </select>
     </label>
     <label className="rg-fl"><span>Cliente</span>
      <select className="rg-in" value={clientId} onChange={event=>setClientId(event.target.value)}>
       <option value="">—</option>
       {clients.map(client=><option key={client.id} value={client.id}>{client.nome}</option>)}
      </select>
     </label>
     <label className="rg-fl"><span>Empresa</span>
      <select className="rg-in" value={empresaId} onChange={event=>setEmpresaId(event.target.value)}>
       <option value="">—</option>
       {empresas.map(empresa=><option key={empresa.id} value={empresa.id}>{empresa.nome}</option>)}
      </select>
     </label>
     <label className="rg-fl"><span>Descrição <i>· opcional</i></span>
      <input className="rg-in" type="text" maxLength={2000} value={detail} onChange={event=>setDetail(event.target.value)} placeholder="Descreva o trabalho separado"/>
     </label>
     {bucket&&<p className="rg-form-note">O horário sai dos intervalos realmente capturados, do mais antigo para o mais recente — por isso não há data nem janela para escolher aqui.</p>}
     {error&&<p role="alert" className="inline-message">{error}</p>}
    </div>
    <div className="rg-drawer-actions">
     <button className="rg-btn lg" type="button" disabled={saving} onClick={onClose}>Cancelar</button>
     <button className="rg-btn lg primary" type="button" disabled={saving||!title.trim()||subtractSeconds<=0||remainingSeconds<0||semDestino} onClick={save}>{saving?'Salvando…':'Salvar novo registro'}</button>
    </div>
   </div>
  </aside>
 </>;
}
