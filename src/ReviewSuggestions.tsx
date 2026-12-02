import {Fragment, useEffect, useRef, useState} from 'react';
import type {SupabaseClient} from '@supabase/supabase-js';
import {Link} from 'react-router-dom';
import {ManualActivity} from './ManualActivity';
import {useConfirm} from './DashboardLayout';
import {aggregateByContext,packSequentially,globalIdleGaps,type EvidenceBlock} from './v2EvidenceBlocks';
import {SplitActivityDialog,duration,timeInput,timeStamp,pendingSeconds,labelFor,type Project,type Client,type Empresa} from './SplitActivityDialog';
import {loadDrafts,prefill,tituloDe,legendaRascunho,type Draft} from './descriptionDrafts';
import {enderecoReal} from './komunic';

export type Activity={day:string;context_key:string;context_label:string;review_label:string|null;apontamento_id:string|null;projeto_id:string|null;app:string;project_hint:string;detected_seconds:number;confirmed_seconds:number;first_seen_at:string;last_seen_at:string};
type Rule={context_key:string;projeto_id:string|null;cliente_id:string|null;empresa_id:string|null};
type ManualEntry={id:string;descricao:string;detalhe?:string|null;horas_gastas:number;projeto_id:string|null};
type LinkedEntry={descricao:string;detalhe:string|null;horas_gastas:number;projeto_id:string|null;cliente_id:string|null;empresa_id:string|null;tipo:string;data:string;hora_inicio:string|null;hora_fim:string|null;record_revision:number};
type ManualGroup={key:string;label:string;seconds:number;count:number;ids:string[]};
type ActivityGroup={key:string;label:string;rows:Activity[];seconds:number;pendingSeconds:number};
export type V2Pending={id:string;day:string;context_key:string;review_label:string;accounted_seconds:number};
const displaySourceUrl=(value:string)=>{
 try{const url=new URL(value);return `${url.protocol}//${url.host}${url.pathname}`}catch{return value}
};
const timeLabel=(value:string)=>new Date(value).toLocaleTimeString('pt-BR',{hour:'2-digit',minute:'2-digit'});
// Contexto usado nos dois lados de uma pausa real (aggregateByContext com
// idleGaps) vira mais de um cartão -- pega o mais recente, a sessão que faz
// mais sentido revisar agora.
const lastBlockFor=(blocks:EvidenceBlock[],contextKey:string)=>{
 const matches=blocks.filter(b=>b.context_key===contextKey);
 return matches[matches.length-1];
};
const siteAddress=(row:Activity)=>row.context_key.startsWith('site:')?`https://${row.context_key.slice(5)}`:null;
export function ReviewSuggestions({db,userId,day,onChanged,pendingOnly=false}:{db:SupabaseClient;userId:string;day:string;onChanged:()=>void;pendingOnly?:boolean}){
 const [rows,setRows]=useState<Activity[]>([]),[manualEntries,setManualEntries]=useState<ManualEntry[]>([]),[projects,setProjects]=useState<Project[]>([]),[sourceUrls,setSourceUrls]=useState<Map<string,string[]>>(new Map());
 const [clients,setClients]=useState<Client[]>([]),[empresas,setEmpresas]=useState<Empresa[]>([]),[rules,setRules]=useState<Rule[]>([]),[allocatedKeys,setAllocatedKeys]=useState<Set<string>>(new Set());
 const [entryById,setEntryById]=useState<Map<string,LinkedEntry>>(new Map());
 const [splitEntryIds,setSplitEntryIds]=useState<Set<string>>(new Set());
 const [loading,setLoading]=useState(true),[saving,setSaving]=useState(false),[deleting,setDeleting]=useState<string|null>(null),[error,setError]=useState(''),[notice,setNotice]=useState('');
 const [selected,setSelected]=useState<string|null>(null),[expanded,setExpanded]=useState<string|null>(null),[activeFilter,setActiveFilter]=useState('all'),[splitRow,setSplitRow]=useState<Activity|null>(null),[editRow,setEditRow]=useState<Activity|null>(null);
 const [projectId,setProjectId]=useState(''),[clientId,setClientId]=useState(''),[empresaId,setEmpresaId]=useState('');
 const remember=true;
 const [title,setTitle]=useState(''),[description,setDescription]=useState(''),[reload,setReload]=useState(0);
 const [entryDate,setEntryDate]=useState(day),[entryHours,setEntryHours]=useState('0'),[entryMinutes,setEntryMinutes]=useState('0'),[entryStart,setEntryStart]=useState(''),[entryEnd,setEntryEnd]=useState('');
 const registerRequestId=useRef<string|null>(null);
 const [drafts,setDrafts]=useState<Map<string,Draft>>(new Map());
 const [draftUsed,setDraftUsed]=useState<Draft|null>(null);
 const [reviewSearch,setReviewSearch]=useState(''),[reviewKind,setReviewKind]=useState('all');
 const [v2Pending,setV2Pending]=useState<V2Pending[]>([]),[hasV2,setHasV2]=useState(false);
 const [v2Blocks,setV2Blocks]=useState<EvidenceBlock[]>([]);
 const [v1Blocks,setV1Blocks]=useState<EvidenceBlock[]>([]);
 const [v2Selected,setV2Selected]=useState<string|null>(null),[v2Title,setV2Title]=useState(''),[v2ProjectId,setV2ProjectId]=useState(''),[v2Saving,setV2Saving]=useState(false);
 const [v2ClientId,setV2ClientId]=useState(''),[v2EmpresaId,setV2EmpresaId]=useState(''),[v2Detail,setV2Detail]=useState('');
 /* Dividir atividade capturada usa o mesmo diálogo de dividir registro
    (SplitActivityDialog); aqui só guardamos qual atividade está aberta. */
 const [splitBucket,setSplitBucket]=useState<V2Pending|null>(null);
 const {confirm:askConfirm,dialog}=useConfirm();
 useEffect(()=>setActiveFilter('all'),[day]);
 useEffect(()=>{
  let live=true;setLoading(true);setError('');
  const nextDate=new Date(`${day}T12:00:00`);nextDate.setDate(nextDate.getDate()+1);
  const nextDay=[nextDate.getFullYear(),String(nextDate.getMonth()+1).padStart(2,'0'),String(nextDate.getDate()).padStart(2,'0')].join('-');
  Promise.all([
   db.from('activity_daily').select('day,context_key,context_label,review_label,apontamento_id,projeto_id,app,project_hint,detected_seconds,confirmed_seconds,first_seen_at,last_seen_at').eq('profile_id',userId).eq('day',day).order('detected_seconds',{ascending:false}),
   db.from('activity_daily_urls').select('context_key,source_url').eq('profile_id',userId).eq('day',day).order('source_url'),
   db.from('projetos').select('id,nome').eq('status','em_andamento').order('nome'),
   db.from('apontamentos').select('id,descricao,detalhe,horas_gastas,projeto_id,cliente_id,empresa_id,tipo,data,hora_inicio,hora_fim,record_revision').eq('profile_id',userId).eq('data',day).eq('modo','manual').eq('status','finalizado').eq('approval_status','aprovado').order('created_at',{ascending:false}),
   db.from('activity_context_rules').select('context_key,projeto_id,cliente_id,empresa_id').eq('profile_id',userId).eq('ativo',true),
   db.from('activity_allocations').select('context_key').eq('profile_id',userId).eq('day',day),
   db.from('clientes').select('id,nome').order('nome'),
   db.from('empresas').select('id,nome').eq('ativo',true).order('nome'),
   // Dia já usa captura V2 (project_activity_buckets) se existir QUALQUER bucket
   // pra ele — confirm_daily_activity (V1) recusa o dia inteiro nesse caso, então
   // a tela não pode oferecer um botão que sempre vai falhar.
   db.from('project_activity_buckets').select('id').eq('profile_id',userId).eq('day',day).limit(1),
   db.from('project_activity_buckets').select('id,day,context_key,review_label,accounted_seconds').eq('profile_id',userId).eq('day',day).is('projeto_id',null).is('apontamento_id',null).gt('accounted_seconds',0).order('accounted_seconds',{ascending:false})
   // Sem filtro de confirmação: precisamos do dia inteiro (confirmado ou não)
   // pra achar as pausas de verdade (globalIdleGaps) — um trecho já
   // confirmado também prova que teve atividade, não é hora vaga.
   ,db.from('activity_capture_segments').select('context_key,raw_start_at,raw_end_at,accounted_seconds,projeto_id,review_projeto_id,review_cliente_id,review_empresa_id').eq('profile_id',userId).gte('raw_start_at',new Date(`${day}T00:00:00-03:00`).toISOString()).lt('raw_start_at',new Date(`${nextDay}T00:00:00-03:00`).toISOString()).order('raw_start_at').limit(5000)
   ,db.from('activity_minute_segments').select('context_key,raw_start_at,raw_end_at,accounted_seconds').eq('profile_id',userId).gte('raw_start_at',new Date(`${day}T00:00:00-03:00`).toISOString()).lt('raw_start_at',new Date(`${nextDay}T00:00:00-03:00`).toISOString()).order('raw_start_at').limit(5000)
   ,db.from('activity_capture_splits').select('context_key,target_start_at,target_end_at,child_entry_id').eq('profile_id',userId).eq('day',day)
  ]).then(([activities,urlResult,projectResult,manualResult,ruleResult,allocResult,clientResult,empresaResult,v2ExistsResult,v2PendingResult,segmentResult,minuteResult,splitResult])=>{
   if(!live)return;
   const firstError=activities.error||projectResult.error||manualResult.error||ruleResult.error||allocResult.error||clientResult.error||empresaResult.error||v2ExistsResult.error||v2PendingResult.error;
   if(firstError)throw firstError;
   setHasV2((v2ExistsResult.data||[]).length>0);setV2Pending((v2PendingResult.data||[]) as V2Pending[]);
   const activityRows=(activities.data||[]) as Activity[],linked=new Set(activityRows.map(row=>row.apontamento_id).filter(Boolean));
   const allEntries=(manualResult.data||[]) as (ManualEntry&LinkedEntry&{id:string})[];
   setRows(activityRows);setManualEntries(allEntries.filter(row=>!linked.has(row.id)));setProjects((projectResult.data||[]) as Project[]);
   const urlMap=new Map<string,string[]>();for(const row of urlResult.data||[]){const values=urlMap.get(row.context_key)||[];if(!values.includes(row.source_url))values.push(row.source_url);urlMap.set(row.context_key,values)}setSourceUrls(urlMap);
   const allV2Segments=(segmentResult.data||[]) as {context_key:string;raw_start_at:string;raw_end_at:string;accounted_seconds:number;projeto_id:string|null;review_projeto_id:string|null;review_cliente_id:string|null;review_empresa_id:string|null}[];
   const pendingV2Segments=allV2Segments.filter(s=>!s.projeto_id&&!s.review_projeto_id&&!s.review_cliente_id&&!s.review_empresa_id);
   const v2Gaps=globalIdleGaps(allV2Segments);
   setV2Blocks(packSequentially(aggregateByContext(pendingV2Segments,v2Gaps),v2Gaps));
   // Minutos que já viraram um apontamento por "Dividir"/"Registrar" continuam
   // na tabela (ela não encolhe como a V2) — tira esses intervalos antes de
   // montar os blocos, senão o mesmo trecho aparece pendente de novo. Pra
   // achar pausa de verdade (globalIdleGaps) usa o dia inteiro, incluindo o
   // que já foi dividido — isso também prova que teve atividade ali.
   const alreadySplit=(splitResult.data||[]) as {context_key:string;target_start_at:string|null;target_end_at:string|null;child_entry_id:string|null}[];
   setSplitEntryIds(new Set(alreadySplit.map(split=>split.child_entry_id).filter((id):id is string=>!!id)));
   const minuteRows=(minuteResult.data||[]) as {context_key:string;raw_start_at:string;raw_end_at:string;accounted_seconds:number}[];
   const stillPending=minuteRows.filter(row=>!alreadySplit.some(split=>split.context_key===row.context_key&&split.target_start_at&&split.target_end_at&&row.raw_start_at>=split.target_start_at&&row.raw_end_at<=split.target_end_at));
   const v1Gaps=globalIdleGaps(minuteRows);
   setV1Blocks(packSequentially(aggregateByContext(stillPending,v1Gaps),v1Gaps));
   setEntryById(new Map(allEntries.map(entry=>[entry.id,{descricao:entry.descricao,detalhe:entry.detalhe||null,horas_gastas:entry.horas_gastas,projeto_id:entry.projeto_id,cliente_id:entry.cliente_id,empresa_id:entry.empresa_id,tipo:entry.tipo,data:entry.data,hora_inicio:entry.hora_inicio,hora_fim:entry.hora_fim,record_revision:entry.record_revision}])));
   setRules((ruleResult.data||[]) as Rule[]);setAllocatedKeys(new Set(((allocResult.data||[]) as {context_key:string}[]).map(row=>row.context_key)));
   setClients((clientResult.data||[]) as Client[]);setEmpresas((empresaResult.data||[]) as Empresa[]);setLoading(false);  }).catch(()=>{if(live){setError('Não foi possível carregar as atividades.');setLoading(false)}});
  return()=>{live=false};
 },[db,userId,day,reload]);
 // À parte da carga principal: sem rascunhos a revisão continua funcionando.
 useEffect(()=>{
  let live=true;setDrafts(new Map());
  void loadDrafts(db,day).then(map=>{if(live)setDrafts(map)});
  return()=>{live=false};
 },[db,userId,day,reload]);
 const ruleFor=(key:string)=>rules.find(rule=>rule.context_key===key);
 function stateFor(row:Activity):'Dividida'|'Classificada'|'A classificar'{
  if(allocatedKeys.has(row.context_key))return 'Dividida';
  if(row.apontamento_id||ruleFor(row.context_key))return 'Classificada';
  return 'A classificar';
 }
 const grouped=new Map<string,ActivityGroup>();
 for(const row of rows){
  const label=labelFor(row),key=/^app:(chatgpt|claude)\\.exe:/.test(row.context_key)?row.context_key:label.toLocaleLowerCase('pt-BR');
  let group=grouped.get(key);
  if(!group){group={key,label,rows:[],seconds:0,pendingSeconds:0};grouped.set(key,group)}
  group.rows.push(row);group.seconds+=Number(row.detected_seconds);group.pendingSeconds+=pendingSeconds(row);
 }
 const allGroups=[...grouped.values()];
 const groups=allGroups.filter(group=>group.seconds>300&&(!pendingOnly||group.pendingSeconds>0)).sort((a,b)=>pendingOnly?b.pendingSeconds-a.pendingSeconds:b.seconds-a.seconds);
 const shortGroups=allGroups.filter(group=>group.seconds<=300&&(!pendingOnly||group.pendingSeconds>0)).sort((a,b)=>b.seconds-a.seconds);
 const shortSeconds=shortGroups.reduce((sum,group)=>sum+group.seconds,0);
 const shortPendingSeconds=shortGroups.reduce((sum,group)=>sum+group.pendingSeconds,0);
 const manualMap=new Map<string,ManualGroup>();
 for(const entry of manualEntries){const label=entry.descricao.trim()||'Atividade manual',key=`${splitEntryIds.has(entry.id)?'capture':'manual'}:${label.toLocaleLowerCase('pt-BR')}`,old=manualMap.get(key);manualMap.set(key,{key,label,seconds:(old?.seconds||0)+Number(entry.horas_gastas)*3600,count:(old?.count||0)+1,ids:[...(old?.ids||[]),entry.id]})}
 const manualGroups=[...manualMap.values()].sort((a,b)=>b.seconds-a.seconds);
 const visibleGroups=activeFilter==='all'?groups:groups.filter(group=>group.key===activeFilter);
 const totalSeconds=allGroups.reduce((sum,group)=>sum+group.seconds,0)+manualGroups.reduce((sum,group)=>sum+group.seconds,0);
 const longest=groups[0];
 const dayLabel=new Date(day+'T12:00:00').toLocaleDateString('pt-BR',{weekday:'long',day:'numeric',month:'long'}).replace('-feira','').replace(',','');
 const current=rows.find(row=>row.context_key===selected);
 const v2Current=v2Pending.find(bucket=>bucket.id===v2Selected);
 function review(row:Activity){
  setSelected(row.context_key);setExpanded(/^app:(chatgpt|claude)\.exe:/.test(row.context_key)?row.context_key:labelFor(row).toLocaleLowerCase('pt-BR'));
  const draft=drafts.get(row.context_key);
  setTitle(tituloDe(row.review_label,draft,labelFor(row)));setDescription(prefill('',draft?.detail,false));setDraftUsed(draft?.detail?draft:null);
  const available=pendingSeconds(row);setEntryDate(row.day);setEntryHours(String(Math.floor(available/3600)));setEntryMinutes(String(Math.floor(available%3600/60)));
  // Horário encaixado (packSequentially) vira o horário oficial salvo, como
  // pedido: a janela real com furos (troca de app no meio) não é mais usada
  // pra preencher o registro — só a ordem de chegada de cada contexto.
  const block=lastBlockFor(v1Blocks,row.context_key);
  if(block){
   setEntryStart(timeInput(block.start_at));setEntryEnd(timeInput(block.end_at));
  }else if(timeInput(row.first_seen_at)===timeInput(row.last_seen_at)){
   // first_seen_at e last_seen_at no mesmo minuto não dá uma janela válida pra
   // RPC (ela exige fim>início) — em vez de deixar os campos em branco (o que
   // salva sem horário nenhum, silenciosamente), usa last_seen_at como fim e
   // volta a duração detectada a partir dele, garantindo um intervalo real.
   const end=new Date(row.last_seen_at);const dayStart=new Date(end);dayStart.setHours(0,0,0,0);
   // entryDate fica fixo no dia do registro: o início não pode cruzar pra
   // véspera, senão timeStamp(entryDate,hhmm) reconstrói uma hora errada.
   const spanSeconds=Math.min(Math.max(60,available),(end.getTime()-dayStart.getTime())/1000);
   const start=new Date(end.getTime()-spanSeconds*1000);
   setEntryStart(timeInput(start.toISOString()));setEntryEnd(timeInput(end.toISOString()));
  }else{
   setEntryStart(timeInput(row.first_seen_at));setEntryEnd(timeInput(row.last_seen_at));
  }
  registerRequestId.current=crypto.randomUUID();
  // Para um contexto já vinculado a um apontamento, o destino real vem do
  // próprio apontamento (activity_daily não guarda cliente/empresa) — nunca
  // da regra, que pode ter mudado desde a confirmação original.
  /* Projeto, cliente e empresa são campos independentes — igual no Registros
     (RecordsContent.saveManual): dá pra combinar os três, não só escolher um. */
  const linked=row.apontamento_id?entryById.get(row.apontamento_id):undefined;
  if(linked){
   setProjectId(linked.projeto_id||'');setClientId(linked.cliente_id||'');setEmpresaId(linked.empresa_id||'');
  }else{
   const rule=ruleFor(row.context_key);
   const hintProjectId=projects.find(p=>p.nome===row.project_hint)?.id||'';
   const projeto=row.projeto_id||rule?.projeto_id||(rule?'':hintProjectId);
   setProjectId(projeto||'');setClientId(rule?.cliente_id||'');setEmpresaId(rule?.empresa_id||'');
  }
  setError('');setNotice('');
 }
 async function confirm(){
  if(!current||saving)return;
  const chosenProjetoId=projectId||null;
  const chosenClienteId=clientId||null;
  const chosenEmpresaId=empresaId||null;
  const availableSeconds=pendingSeconds(current);
  const selectedSeconds=availableSeconds;
  if(selectedSeconds<=0){
   setError('Não há tempo pendente para registrar.');return;
  }
  setSaving(true);setError('');
  const {error:saveError}=await db.rpc('split_pending_daily_activity',{
   p_day:day,p_target_day:current.day,p_context_key:current.context_key,p_request_id:registerRequestId.current||crypto.randomUUID(),
   p_title:title.trim()||labelFor(current),p_detail:description.trim()||null,p_seconds:selectedSeconds,
   p_inicio:timeStamp(current.day,entryStart),p_fim:timeStamp(current.day,entryEnd),
   p_projeto_id:chosenProjetoId,p_cliente_id:chosenClienteId,p_empresa_id:chosenEmpresaId
  });
  if(saveError){setSaving(false);setError('Não foi possível registrar o tempo. Atualize a lista e tente novamente.');return}
  const destinosEscolhidos=(chosenProjetoId?1:0)+(chosenClienteId?1:0)+(chosenEmpresaId?1:0);
  // upsert_context_rule ainda exige escolher só um (é a regra de auto-classificação
  // da próxima vez que este contexto aparecer, não o registro em si) — com mais de
  // um destino combinado aqui, não dá pra lembrar essa combinação específica.
  if(remember&&destinosEscolhidos<=1){
   const {error:ruleError}=await db.rpc('upsert_context_rule',{p_context_key:current.context_key,p_projeto_id:chosenProjetoId,p_cliente_id:chosenClienteId,p_empresa_id:chosenEmpresaId});
   if(ruleError){setSaving(false);setSelected(null);setNotice('Tempo registrado, mas não foi possível lembrar esta escolha.');setReload(n=>n+1);onChanged();return}
  }
  setSaving(false);setSelected(null);
  const base=selectedSeconds<pendingSeconds(current)?'Registro criado; o tempo restante continua pendente.':'Tempo registrado como apontamento oficial.';
  setNotice(remember&&destinosEscolhidos>1?`${base} Como mais de um destino foi escolhido, essa combinação não foi lembrada para a próxima vez.`:base);
  setReload(n=>n+1);onChanged();
 }
 /* Projeto, cliente e empresa são independentes: escolher um não mexe nos
    outros dois — dá pra combinar os três, ou deixar todos em branco (interno).
    Igual ao Registros (RecordsContent.saveManual). */
 function pickProjeto(value:string){setProjectId(value)}
 function pickCliente(value:string){setClientId(value)}
 function pickEmpresa(value:string){setEmpresaId(value)}
 function reviewV2(bucket:V2Pending){
  setV2Selected(bucket.id);setV2Title(bucket.review_label);setV2Detail('');setV2ProjectId('');setV2ClientId('');setV2EmpresaId('');setSplitBucket(null);setError('');setNotice('');
 }
 async function confirmV2(){
  const bucket=v2Pending.find(b=>b.id===v2Selected);
  if(!bucket||v2Saving)return;
  const cleanTitle=v2Title.trim().slice(0,160);
  if(!cleanTitle)return;
  if(!v2ProjectId&&!v2ClientId&&!v2EmpresaId)return;
  setV2Saving(true);setError('');
  const {data:entryId,error:saveError}=await db.rpc('confirm_v2_project_activity',{
   p_bucket_id:bucket.id,p_title:cleanTitle,
   p_projeto_id:v2ProjectId||null,
   p_cliente_id:v2ClientId||null,
   p_empresa_id:v2EmpresaId||null
  });
  if(saveError){setV2Saving(false);setError('Não foi possível registrar o tempo. Atualize a lista e tente novamente.');return}
  /* A RPC monta o apontamento a partir dos segmentos e não recebe descrição;
     ela é gravada depois, direto no registro que acabou de nascer. */
  if(v2Detail.trim()&&entryId){
   const {error:detailError}=await db.from('apontamentos').update({detalhe:v2Detail.trim()}).eq('id',entryId);
   if(detailError){setV2Saving(false);setError('Tempo registrado, mas a descrição não foi salva: '+detailError.message);return}
  }
  setV2Saving(false);
  setV2Selected(null);setNotice('Tempo registrado como apontamento oficial.');setReload(n=>n+1);onChanged();
 }
 function reviewSplitV2(bucket:V2Pending){
  setSplitBucket(bucket);setV2Selected(null);setError('');setNotice('');
 }
 /* V2 exige exatamente um destino, mas a mecânica de "escolher um limpa os
    outros dois" é a mesma do registro V1. */
 // Projeto, cliente e empresa são independentes, igual no V1: dá pra combinar.
 function pickV2Projeto(value:string){setV2ProjectId(value)}
 function pickV2Cliente(value:string){setV2ClientId(value)}
 function pickV2Empresa(value:string){setV2EmpresaId(value)}
 async function removeManual(group:ManualGroup){
  if(deleting)return;
  if(group.key.startsWith('capture:')){
   if(!await askConfirm({title:'Devolver para a revisão',message:group.count===1?`Devolver “${group.label}” para a fila de revisão?`:`Devolver os ${group.count} registros de “${group.label}” para a fila de revisão?`,confirmLabel:'Devolver'}))return;
   setDeleting(group.key);setError('');setNotice('');
   for(const id of group.ids){
    const {error:returnError}=await db.rpc('devolver_registro_para_revisao',{p_apontamento_id:id});
    if(returnError){setDeleting(null);setError('Não foi possível devolver todos os registros. Atualize a lista e tente novamente.');setReload(value=>value+1);onChanged();return}
   }
   setDeleting(null);setNotice('Tempo devolvido para a fila de revisão.');setReload(value=>value+1);onChanged();return;
  }
  if(!await askConfirm({title:'Excluir atividade',message:group.count===1?`Excluir a atividade “${group.label}”?`:`Excluir as ${group.count} atividades agrupadas em “${group.label}”?`,confirmLabel:'Excluir',danger:true}))return;
  setDeleting(group.key);setError('');setNotice('');
  const {error:deleteError}=await db.rpc('delete_manual_activities',{p_ids:group.ids});
  setDeleting(null);
  if(deleteError){setError('Não foi possível excluir a atividade manual. Atualize a página e tente novamente.');return}
  setNotice(group.count===1?'Atividade manual excluída.':'Atividades manuais excluídas.');setReload(value=>value+1);onChanged();
 }
 async function deleteConfirmation(row:Activity){
  if(deleting)return;
  if(!await askConfirm({title:'Excluir apontamento',message:`Excluir o apontamento oficial de "${labelFor(row)}"? O tempo volta a ficar pendente para registrar de novo.`,confirmLabel:'Excluir',danger:true}))return;
  setDeleting(row.context_key);setError('');setNotice('');
  const {error:deleteError}=await db.rpc('delete_context_confirmation',{p_day:day,p_context_key:row.context_key});
  setDeleting(null);
  if(deleteError){setError('Não foi possível excluir o apontamento. Atualize a lista e tente novamente.');return}
  setNotice('Apontamento excluído; o tempo voltou a ficar pendente.');setReload(n=>n+1);onChanged();
 }
 if(pendingOnly){
  const matchesReview=(key:string,label:string)=> (reviewKind==='all'||(reviewKind==='sites')===key.startsWith('site:'))&&`${label} ${key}`.toLocaleLowerCase('pt-BR').includes(reviewSearch.trim().toLocaleLowerCase('pt-BR'));
  const visibleBuckets=v2Pending.filter(bucket=>matchesReview(bucket.context_key,bucket.review_label));
  const pendingRows=(hasV2?[]:rows).filter(row=>pendingSeconds(row)>0&&!allocatedKeys.has(row.context_key)&&matchesReview(row.context_key,labelFor(row))).sort((a,b)=>pendingSeconds(b)-pendingSeconds(a));
  const pendingTotal=pendingRows.reduce((sum,row)=>sum+pendingSeconds(row),0)+visibleBuckets.reduce((sum,row)=>sum+Number(row.accounted_seconds||0),0);
  return <section id="suggestions" className="suggestions-panel review-queue">
   <div className="review-queue-head"><div><span>FILA DE REVISÃO</span><h2>Atividades sem registro</h2><p>Confira o contexto e registre somente o tempo correto.</p></div><strong>{pendingRows.length+visibleBuckets.length} PENDENTES <i>·</i> {duration(pendingTotal)}</strong></div>
   {error&&<p role="alert" className="inline-message">{error}</p>}{notice&&<p role="status" className="inline-message">{notice}</p>}
   <div className="review-queue-toolbar"><div role="group" aria-label="Filtrar atividades">{[['all','Todas'],['apps','Aplicativos'],['sites','Sites']].map(([value,label])=><button type="button" key={value} aria-pressed={reviewKind===value} onClick={()=>setReviewKind(value)}>{label}</button>)}</div><input type="search" aria-label="Buscar atividade" placeholder="Buscar atividade ou contexto" value={reviewSearch} onChange={event=>setReviewSearch(event.target.value)}/></div>
   {loading?<p className="empty">Carregando atividades…</p>:pendingRows.length+visibleBuckets.length===0?<div className="review-queue-empty"><b>{reviewSearch||reviewKind!=='all'?'Nenhuma atividade encontrada.':'Tudo revisado neste dia.'}</b><span>Não há atividades aguardando registro.</span></div>:<div className="review-queue-list"><div className="review-queue-columns" aria-hidden="true"><span>ATIVIDADE E CONTEXTO</span><span>PERÍODO DETECTADO</span><span>DURAÇÃO</span><span>AÇÕES</span></div>
    {pendingRows.map(row=>{
     const sources=(sourceUrls.get(row.context_key)||[]).map(displaySourceUrl).map(enderecoReal);
     const dayLabelShort=new Date(`${row.day}T12:00:00`).toLocaleDateString('pt-BR',{day:'2-digit',month:'short'});
     // Horário encaixado (sem buracos): vem de packSequentially, cai pro
     // horário real só se por algum motivo o contexto não tiver bloco ainda.
     const block=lastBlockFor(v1Blocks,row.context_key);
     const pending=pendingSeconds(row);
     const periodo=block?{start:block.start_at,end:block.end_at}:{start:row.first_seen_at,end:row.last_seen_at};
     return <article className={`review-activity${selected===row.context_key?' is-selected':''}`} key={row.context_key}>
      <div className="review-activity-main"><div className="review-activity-title">{labelFor(row)}</div><div className="review-activity-sub">{row.app}{row.project_hint?` · ${row.project_hint}`:''}</div>
       {sources.length>0?<a className="review-activity-url" href={sources[0]} target="_blank" rel="noreferrer" title={sources[0]}>{sources[0]}</a>:<span className="review-activity-url is-muted">URL não disponível para este aplicativo</span>}
      </div>
      <div className="review-activity-period"><b>{timeLabel(periodo.start)} – {timeLabel(periodo.end)}</b><span>{dayLabelShort} · horário encaixado</span></div>
      <strong className="review-activity-duration">{duration(pending)}</strong>
      <div className="review-activity-actions"><button type="button" disabled={saving||hasV2} onClick={()=>review(row)}>{selected===row.context_key?'Editando':'Editar'}</button><button type="button" disabled={saving||hasV2} onClick={()=>setSplitRow(row)}>Dividir</button><button type="button" className="is-primary" disabled={saving||hasV2} onClick={()=>review(row)}>Registrar</button></div>
     </article>;
    })}
    {visibleBuckets.map(bucket=>{
     const range=lastBlockFor(v2Blocks,bucket.context_key);
     const siteUrl=bucket.context_key.startsWith('site:')?`https://${bucket.context_key.slice(5)}`:null;
     return <article className="review-activity" key={bucket.id}><div className="review-activity-main"><div className="review-activity-title">{bucket.review_label}</div><div className="review-activity-sub">Atividade de projeto detectada automaticamente</div>{siteUrl?<a className="review-activity-url" href={siteUrl} target="_blank" rel="noreferrer">{siteUrl}</a>:<span className="review-activity-url is-muted">Captura do aplicativo</span>}</div><div className="review-activity-period"><b>{range?`${timeLabel(range.start_at)} – ${timeLabel(range.end_at)}`:new Date(`${day}T12:00:00`).toLocaleDateString('pt-BR',{day:'2-digit',month:'short'})}</b><span>{range?'horário encaixado':'período não disponível'}</span></div><strong className="review-activity-duration">{duration(Number(bucket.accounted_seconds))}</strong><div className="review-activity-actions"><button type="button" onClick={()=>reviewV2(bucket)}>Editar</button><button type="button" onClick={()=>reviewSplitV2(bucket)}>Dividir</button><button type="button" className="is-primary" onClick={()=>reviewV2(bucket)}>Registrar</button></div>
     </article>;
    })}
   </div>}
   {current&&<><div className="rg-scrim show" onMouseDown={()=>setSelected(null)}/>
   <aside className="rg-drawer show" role="dialog" aria-modal="true" aria-label="Revisão da atividade">
    <div className="rg-drawer-head"><div className="d-eyebrow">REVISÃO DA ATIVIDADE</div><h3>{labelFor(current)}</h3></div>
    <div className="rg-form">
     <div className="rg-form-fields">
      <p className="rg-form-note">{duration(pendingSeconds(current))} aguardam registro. A captura original fica preservada.</p>
      <label className="rg-fl"><span>Atividade</span><input className="rg-in" value={title} disabled/></label>
      <div className="rg-form-row">
       <label className="rg-fl"><span>Início</span><input className="rg-in" type="time" value={entryStart} disabled/></label>
       <label className="rg-fl"><span>Fim</span><input className="rg-in" type="time" value={entryEnd} disabled/></label>
      </div>
      <label className="rg-fl"><span>Empresa</span>
       <select className="rg-in" value={empresaId} onChange={e=>pickEmpresa(e.target.value)}>
        <option value="">—</option>
        {empresas.map(empresa=><option key={empresa.id} value={empresa.id}>{empresa.nome}</option>)}
       </select>
      </label>
      <label className="rg-fl"><span>Projeto</span>
       <select className="rg-in" value={projectId} onChange={e=>pickProjeto(e.target.value)}>
        <option value="">Interno</option>
        {projects.map(project=><option key={project.id} value={project.id}>{project.nome}</option>)}
       </select>
      </label>
      <label className="rg-fl"><span>Cliente</span>
       <select className="rg-in" value={clientId} onChange={e=>pickCliente(e.target.value)}>
        <option value="">—</option>
        {clients.map(client=><option key={client.id} value={client.id}>{client.nome}</option>)}
       </select>
      </label>
      <div className="rg-form-row three">
       <label className="rg-fl"><span>Data</span><input className="rg-in" type="date" value={entryDate} disabled/></label>
       <label className="rg-fl"><span>Horas</span><input className="rg-in" type="number" value={entryHours} disabled/></label>
       <label className="rg-fl"><span>Minutos</span><input className="rg-in" type="number" value={entryMinutes} disabled/></label>
      </div>
      <label className="rg-fl"><span>Descrição <i>· opcional</i></span><textarea className="rg-in rg-textarea" rows={draftUsed?7:3} value={description} maxLength={2000} placeholder="Detalhes que ajudem a lembrar depois" onChange={e=>setDescription(e.target.value)}/></label>
      {draftUsed&&<p className="rg-form-note">{legendaRascunho(draftUsed)}</p>}
      <p className="rg-form-note">Atividade, horário, data e duração vêm da captura e ficam fixos. Só projeto, cliente, empresa e descrição podem mudar.</p>
      {hasV2&&<p className="rg-form-note">Este dia usa captura V2; registre os buckets de projeto na seção própria.</p>}
      {error&&<p role="alert" className="inline-message">{error}</p>}
     </div>
     <div className="rg-drawer-actions">
      <button className="rg-btn lg" type="button" disabled={saving} onClick={()=>setSelected(null)}>Cancelar</button>
      <button className="rg-btn lg primary" type="button" disabled={saving||hasV2||!title.trim()} onClick={confirm}>{saving?'Registrando…':'Salvar e registrar'}</button>
     </div>
    </div>
   </aside></>}
   {v2Current&&<><div className="rg-scrim show" onMouseDown={()=>setV2Selected(null)}/>
   <aside className="rg-drawer show" role="dialog" aria-modal="true" aria-label="Revisão da atividade">
    <div className="rg-drawer-head"><div className="d-eyebrow">REVISÃO DA ATIVIDADE</div><h3>{v2Current.review_label}</h3></div>
    <div className="rg-form">
     <div className="rg-form-fields">
      <p className="rg-form-note">{duration(Number(v2Current.accounted_seconds))} detectados. Escolha o destino.</p>
      <label className="rg-fl"><span>Atividade</span><input className="rg-in" value={v2Current.review_label} disabled/></label>
      {(()=>{const ev=lastBlockFor(v2Blocks,v2Current.context_key);return <div className="rg-form-row">
       <label className="rg-fl"><span>Início</span><input className="rg-in" value={ev?timeLabel(ev.start_at):'Não disponível'} disabled/></label>
       <label className="rg-fl"><span>Fim</span><input className="rg-in" value={ev?timeLabel(ev.end_at):'Não disponível'} disabled/></label>
      </div>})()}
      <label className="rg-fl"><span>Empresa</span>
       <select className="rg-in" value={v2EmpresaId} onChange={e=>pickV2Empresa(e.target.value)}>
        <option value="">—</option>
        {empresas.map(emp=><option key={emp.id} value={emp.id}>{emp.nome}</option>)}
       </select>
      </label>
      <label className="rg-fl"><span>Projeto</span>
       <select className="rg-in" value={v2ProjectId} onChange={e=>pickV2Projeto(e.target.value)}>
        <option value="">Selecione um projeto</option>
        {projects.map(project=><option key={project.id} value={project.id}>{project.nome}</option>)}
       </select>
      </label>
      <label className="rg-fl"><span>Cliente</span>
       <select className="rg-in" value={v2ClientId} onChange={e=>pickV2Cliente(e.target.value)}>
        <option value="">—</option>
        {clients.map(c=><option key={c.id} value={c.id}>{c.nome}</option>)}
       </select>
      </label>
      <div className="rg-form-row three">
       <label className="rg-fl"><span>Data</span><input className="rg-in" value={new Date(`${day}T12:00:00`).toLocaleDateString('pt-BR')} disabled/></label>
       <label className="rg-fl"><span>Horas</span><input className="rg-in" value={Math.floor(Number(v2Current.accounted_seconds)/3600)} disabled/></label>
       <label className="rg-fl"><span>Minutos</span><input className="rg-in" value={Math.floor(Number(v2Current.accounted_seconds)%3600/60)} disabled/></label>
      </div>
      <label className="rg-fl"><span>Descrição <i>· opcional</i></span><textarea className="rg-in rg-textarea" rows={3} value={v2Detail} maxLength={2000} placeholder="Detalhes que ajudem a lembrar depois" onChange={e=>setV2Detail(e.target.value)}/></label>
      <p className="rg-form-note">O horário mostrado é encaixado (sem os intervalos em outros apps); a duração vem da captura automática. O horário salvo no registro pode variar um pouco, calculado a partir da evidência real. Pra separar só uma parte do tempo, use “Dividir”.</p>
      {error&&<p role="alert" className="inline-message">{error}</p>}
     </div>
     <div className="rg-drawer-actions">
      <button className="rg-btn lg" type="button" onClick={()=>setV2Selected(null)}>Cancelar</button>
      <button className="rg-btn lg primary" type="button" disabled={v2Saving||!v2Title.trim()||!v2ProjectId&&!v2ClientId&&!v2EmpresaId} onClick={confirmV2}>{v2Saving?'Registrando…':'Registrar tempo'}</button>
     </div>
    </div>
   </aside></>}
   {editRow&&<EditActivityDialog db={db} row={editRow} entry={entryById.get(editRow.apontamento_id||'')} projects={projects} clients={clients} empresas={empresas} onClose={()=>setEditRow(null)} onSaved={()=>{setEditRow(null);setNotice('Registro atualizado.');setReload(n=>n+1);onChanged()}}/>}
   {splitRow&&<SplitActivityDialog db={db} row={splitRow} projects={projects} clients={clients} empresas={empresas} pending onClose={()=>setSplitRow(null)} onSaved={()=>{setSplitRow(null);setNotice('Tempo dividido; o saldo continua pendente.');setReload(n=>n+1);onChanged()}}/>}
   {splitBucket&&<SplitActivityDialog db={db} bucket={splitBucket} day={day} projects={projects} clients={clients} empresas={empresas} pending onClose={()=>setSplitBucket(null)} onSaved={()=>{setSplitBucket(null);setNotice('Tempo dividido; o saldo continua pendente.');setReload(n=>n+1);onChanged()}}/>}
   {dialog}
  </section>
 }
 return <section id="suggestions" className="suggestions-panel">
  {!pendingOnly&&<div className="section-head day-heading"><div><h2>Seu dia, {dayLabel}</h2>{!loading&&groups.length>0&&<p className="day-summary">Foram detectados <b>{duration(totalSeconds)}</b> em {groups.length} {groups.length===1?'ferramenta ou site':'ferramentas e sites'}. Seu foco mais longo foi de <b>{duration(longest.seconds)}</b> em {longest.label}.</p>}</div><button className="review-btn update-day" disabled={loading} onClick={()=>setReload(n=>n+1)}>Atualizar</button></div>}
  {!pendingOnly&&!loading&&groups.length>0&&<div className="day-chips" aria-label="Filtrar atividades"><button className={`day-chip ${activeFilter==='all'?'active':''}`} onClick={()=>setActiveFilter('all')}>Tudo</button>{groups.map((group,index)=><button className={`day-chip ${activeFilter===group.key?'active':''}`} key={group.key} onClick={()=>setActiveFilter(group.key)}><i className={`chip-color color-${index%4}`}/>{group.label}</button>)}</div>}
  {error&&<p role="alert" className="inline-message">{error}</p>}
  {!pendingOnly&&<ManualActivity db={db} projects={projects} day={day} onSaved={()=>{setReload(n=>n+1);onChanged()}}/>}
  {notice&&<p role="status" className="inline-message">{notice}</p>}
  {!loading&&hasV2&&(!pendingOnly||v2Pending.length>0)&&<div className="suggestion-group">
   <div className="review-summary-row">
    <div className="summary-title"><b>Atividades sem registro</b></div>
    <small>{v2Pending.length===0?'Todas as atividades detectadas já estão nos registros.':`${v2Pending.length} ${v2Pending.length===1?'atividade aguarda':'atividades aguardam'} registro.`}</small>
   </div>
   {v2Pending.map(bucket=><div className="suggestion" key={bucket.id}>
    <div className="suggestion-main"><b>{bucket.review_label}</b></div>
    <strong>{duration(Number(bucket.accounted_seconds))}</strong>
    <button className="review-btn" onClick={()=>reviewV2(bucket)}>Registrar tempo</button>
    <button className="review-btn" onClick={()=>reviewSplitV2(bucket)}>Dividir</button>
   </div>)}
  </div>}
  {v2Current&&<><div className="rg-scrim show" onMouseDown={()=>setV2Selected(null)}/>
  <aside className="rg-drawer show" role="dialog" aria-modal="true" aria-label={`Registrar ${v2Current.review_label}`}>
   <div className="rg-drawer-head"><div className="d-eyebrow">REGISTRAR</div><h3>{v2Current.review_label}</h3></div>
   <div className="rg-form">
    <div className="rg-form-fields">
     <p className="rg-form-note">{duration(Number(v2Current.accounted_seconds))} capturados automaticamente. Escolha o destino.</p>
     <label className="rg-fl"><span>Descrição <i>· opcional</i></span><textarea className="rg-in rg-textarea" rows={3} value={v2Detail} maxLength={2000} placeholder="Detalhes do trabalho" onChange={e=>setV2Detail(e.target.value)}/></label>
     {(()=>{const ev=lastBlockFor(v2Blocks,v2Current.context_key);return <div className="rg-form-row">
      <label className="rg-fl"><span>Início</span><input className="rg-in" value={ev?timeLabel(ev.start_at):'Não disponível'} disabled/></label>
      <label className="rg-fl"><span>Fim</span><input className="rg-in" value={ev?timeLabel(ev.end_at):'Não disponível'} disabled/></label>
     </div>})()}
     <label className="rg-fl"><span>Projeto</span>
      <select className="rg-in" value={v2ProjectId} onChange={e=>pickV2Projeto(e.target.value)}>
       <option value="">Selecione um projeto</option>
       {projects.map(p=><option key={p.id} value={p.id}>{p.nome}</option>)}
      </select>
     </label>
     <label className="rg-fl"><span>Cliente</span>
      <select className="rg-in" value={v2ClientId} onChange={e=>pickV2Cliente(e.target.value)}>
       <option value="">—</option>
       {clients.map(c=><option key={c.id} value={c.id}>{c.nome}</option>)}
      </select>
     </label>
     <label className="rg-fl"><span>Empresa</span>
      <select className="rg-in" value={v2EmpresaId} onChange={e=>pickV2Empresa(e.target.value)}>
       <option value="">—</option>
       {empresas.map(emp=><option key={emp.id} value={emp.id}>{emp.nome}</option>)}
      </select>
     </label>
     <div className="rg-form-row three">
      <label className="rg-fl"><span>Data</span><input className="rg-in" value={new Date(`${day}T12:00:00`).toLocaleDateString('pt-BR')} disabled/></label>
      <label className="rg-fl"><span>Horas</span><input className="rg-in" value={Math.floor(Number(v2Current.accounted_seconds)/3600)} disabled/></label>
      <label className="rg-fl"><span>Minutos</span><input className="rg-in" value={Math.floor(Number(v2Current.accounted_seconds)%3600/60)} disabled/></label>
     </div>
     <p className="rg-form-note">O horário mostrado é encaixado (sem os intervalos em outros apps); a duração vem da captura automática. O horário salvo no registro pode variar um pouco, calculado a partir da evidência real. Pra separar só uma parte do tempo, use “Dividir”.</p>
     {error&&<p role="alert" className="inline-message">{error}</p>}
    </div>
    <div className="rg-drawer-actions">
     <button className="rg-btn lg" type="button" disabled={v2Saving} onClick={()=>setV2Selected(null)}>Cancelar</button>
     <button className="rg-btn lg primary" type="button" disabled={v2Saving||!v2Title.trim()||!v2ProjectId&&!v2ClientId&&!v2EmpresaId} onClick={confirmV2}>{v2Saving?'Salvando…':'Registrar tempo'}</button>
    </div>
   </div>
  </aside></>}
  {loading?<p className="empty">Carregando atividades…</p>:<>
   {groups.length===0&&shortGroups.length===0&&(pendingOnly||manualGroups.length===0)&&v2Pending.length===0?<div className="empty-row"><p>Nenhuma atividade pendente de registro neste dia.</p></div>:<div className="review-summary">{visibleGroups.map(group=><Fragment key={group.key}>
    <div className="suggestion-group"><div className="review-summary-row"><div className="summary-title"><b>{group.label}</b><button className="summary-details" aria-expanded={expanded===group.key} onClick={()=>setExpanded(expanded===group.key?null:group.key)}>{expanded===group.key?'Ocultar detalhes':'Ver detalhes'}</button></div><strong>{duration(group.seconds)}</strong><small>{group.pendingSeconds>0?`${duration(group.pendingSeconds)} restantes para registrar.`:'Tempo totalmente registrado.'}</small></div></div>
    {expanded===group.key&&<div className="detail-backdrop" role="presentation" onMouseDown={()=>setExpanded(null)}><section className="detail-dialog" role="dialog" aria-modal="true" aria-label={`Detalhes de ${group.label}`} onMouseDown={event=>event.stopPropagation()}><header className="detail-header"><div><small>DETALHES DO REGISTRO</small><h3>{group.label}</h3></div><strong>{duration(group.seconds)}</strong><button onClick={()=>setExpanded(null)} aria-label="Fechar detalhes">Fechar</button></header><div className="suggestion-list">{group.rows.map(row=><div className="suggestion" key={row.context_key}>
     <div className="suggestion-main" data-state={stateFor(row)}><b>{row.review_label||row.context_label}</b><span>{row.app} · {new Date(row.first_seen_at).toLocaleTimeString('pt-BR',{hour:'2-digit',minute:'2-digit'})}–{new Date(row.last_seen_at).toLocaleTimeString('pt-BR',{hour:'2-digit',minute:'2-digit'})}</span>{(sourceUrls.get(row.context_key)||[]).map(url=><a className="activity-source-url" key={url} href={url} target="_blank" rel="noreferrer" title={url}>{url}</a>)}</div>
     <strong>{duration(Number(row.detected_seconds))}</strong>
     {row.apontamento_id&&Number(row.confirmed_seconds)>0&&<button className="review-btn" onClick={()=>setEditRow(row)}>Editar registro</button>} {pendingSeconds(row)>0&&(hasV2?<small>Este dia já usa a captura automática de projetos — registre pela seção acima.</small>:<button className="review-btn" onClick={()=>review(row)}>{row.apontamento_id?'Registrar restante':'Registrar tempo'}</button>)} {row.apontamento_id&&Number(row.confirmed_seconds)>0&&<button className="review-btn" onClick={()=>setSplitRow(row)}>Dividir registro</button>}
     {row.apontamento_id&&<button className="manual-delete" disabled={!!deleting} onClick={()=>deleteConfirmation(row)}>{deleting===row.context_key?'Excluindo…':'Excluir'}</button>}
    </div>)}</div></section></div>}
   </Fragment>)}
   {!pendingOnly&&activeFilter==='all'&&manualGroups.map(group=><div className="suggestion-group manual-territory" key={group.key}><div className="review-summary-row"><div className="summary-title"><b>{group.label}</b><button className="manual-delete" disabled={!!deleting} onClick={()=>removeManual(group)}>{deleting===group.key?'Processando…':group.key.startsWith('capture:')?'Devolver':'Excluir'}</button></div><strong>{duration(group.seconds)}</strong><small>{group.key.startsWith('capture:')?'Registro criado a partir da captura.':group.count===1?'Atividade adicionada manualmente.':`${group.count} atividades manuais agrupadas.`}</small></div></div>)}
   {activeFilter==='all'&&shortGroups.length>0&&<Fragment><div className="suggestion-group"><div className="review-summary-row"><div className="summary-title"><b>Outras atividades curtas</b><button className="summary-details" aria-expanded={expanded==='__short__'} onClick={()=>setExpanded(expanded==='__short__'?null:'__short__')}>{expanded==='__short__'?'Ocultar detalhes':'Ver detalhes'}</button></div><strong>{duration(shortSeconds)}</strong><small>{shortPendingSeconds>0?`${duration(shortPendingSeconds)} restantes para registrar.`:'Tempo totalmente registrado.'}</small></div></div>
    {expanded==='__short__'&&<div className="detail-backdrop" role="presentation" onMouseDown={()=>setExpanded(null)}><section className="detail-dialog" role="dialog" aria-modal="true" aria-label="Detalhes das atividades curtas" onMouseDown={event=>event.stopPropagation()}><header className="detail-header"><div><small>DETALHES DO REGISTRO</small><h3>Outras atividades curtas</h3></div><strong>{duration(shortSeconds)}</strong><button onClick={()=>setExpanded(null)} aria-label="Fechar detalhes">Fechar</button></header><div className="suggestion-list">{shortGroups.map(group=><div className="suggestion" key={group.key}><div className="suggestion-main"><b>{group.label}</b><span>{group.rows.map(row=>siteAddress(row)||row.app).join(' · ')}</span></div><strong>{duration(group.seconds)}</strong></div>)}</div></section></div>}
   </Fragment>}
   </div>}
  </>}
  {current&&pendingSeconds(current)>0&&<><div className="rg-scrim show" onMouseDown={()=>setSelected(null)}/>
  <aside className="rg-drawer show" role="dialog" aria-modal="true" aria-label={`Registrar ${labelFor(current)}`}>
   <div className="rg-drawer-head"><div className="d-eyebrow">REGISTRAR</div><h3>{labelFor(current)}</h3></div>
   <div className="rg-form">
    <div className="rg-form-fields">
     <p className="rg-form-note">{duration(pendingSeconds(current))} de tempo novo. {current.apontamento_id?'Você pode trocar o destino — inclusive vincular ou remover um projeto.':ruleFor(current.context_key)?'Destino pré-preenchido pela regra lembrada — confirme ou troque.':'Escolha um destino ou deixe como atividade interna.'}</p>
     <label className="rg-fl"><span>Atividade</span><input className="rg-in" value={title} disabled/></label>
     <div className="rg-form-row">
      <label className="rg-fl"><span>Início</span><input className="rg-in" type="time" value={entryStart} disabled/></label>
      <label className="rg-fl"><span>Fim</span><input className="rg-in" type="time" value={entryEnd} disabled/></label>
     </div>
     <label className="rg-fl"><span>Empresa</span>
      <select className="rg-in" value={empresaId} onChange={e=>pickEmpresa(e.target.value)}>
       <option value="">—</option>
       {empresas.map(emp=><option key={emp.id} value={emp.id}>{emp.nome}</option>)}
      </select>
     </label>
     <label className="rg-fl"><span>Projeto</span>
      <select className="rg-in" value={projectId} onChange={e=>pickProjeto(e.target.value)}>
       <option value="">Interno</option>
       {projects.map(p=><option key={p.id} value={p.id}>{p.nome}</option>)}
      </select>
     </label>
     <label className="rg-fl"><span>Cliente</span>
      <select className="rg-in" value={clientId} onChange={e=>pickCliente(e.target.value)}>
       <option value="">—</option>
       {clients.map(c=><option key={c.id} value={c.id}>{c.nome}</option>)}
      </select>
     </label>
     <div className="rg-form-row three">
      <label className="rg-fl"><span>Data</span><input className="rg-in" type="date" value={entryDate} disabled/></label>
      <label className="rg-fl"><span>Horas</span><input className="rg-in" type="number" value={entryHours} disabled/></label>
      <label className="rg-fl"><span>Minutos</span><input className="rg-in" type="number" value={entryMinutes} disabled/></label>
     </div>
     <label className="rg-fl"><span>Descrição <i>· opcional</i></span><textarea className="rg-in rg-textarea" rows={draftUsed?7:3} value={description} maxLength={2000} placeholder="Detalhes que ajudem a lembrar depois" onChange={e=>setDescription(e.target.value)}/></label>
      {draftUsed&&<p className="rg-form-note">{legendaRascunho(draftUsed)}</p>}
     <p className="rg-form-note">Atividade, horário, data e duração vêm da captura e ficam fixos. Só projeto, cliente, empresa e descrição podem mudar.</p>
     {error&&<p role="alert" className="inline-message">{error}</p>}
    </div>
    <div className="rg-drawer-actions">
     <button className="rg-btn lg" type="button" disabled={saving} onClick={()=>setSelected(null)}>Cancelar</button>
     <button className="rg-btn lg primary" type="button" disabled={saving||!title.trim()} onClick={confirm}>{saving?'Salvando…':'Registrar tempo'}</button>
    </div>
   </div>
  </aside></>}
  {editRow&&<EditActivityDialog db={db} row={editRow} entry={entryById.get(editRow.apontamento_id||'')} projects={projects} clients={clients} empresas={empresas} onClose={()=>setEditRow(null)} onSaved={()=>{setEditRow(null);setNotice("Registro atualizado.");setReload(n=>n+1);onChanged()}}/>} {splitRow&&<SplitActivityDialog db={db} row={splitRow} projects={projects} clients={clients} empresas={empresas} onClose={()=>setSplitRow(null)} onSaved={()=>{setSplitRow(null);setNotice("Atividade dividida e novo apontamento criado.");setReload(n=>n+1);onChanged()}}/>} {splitBucket&&<SplitActivityDialog db={db} bucket={splitBucket} day={day} projects={projects} clients={clients} empresas={empresas} pending onClose={()=>setSplitBucket(null)} onSaved={()=>{setSplitBucket(null);setNotice('Tempo dividido; o saldo continua pendente.');setReload(n=>n+1);onChanged()}}/>} {dialog}</section>;
}

/* Registro vindo da coleta automática (ver checar_acesso_apontamento): só
   projeto, cliente, empresa e descrição (detalhe) são editáveis aqui —
   atividade, horário, data e duração ficam fixos, pois vêm da continuidade
   real capturada pelo agente. horas_gastas/data continuam exigindo o caminho
   auditado (editar_registro_completo) mesmo sem mudar de valor; quando o
   texto (atividade) muda é que entraria editar_atividade_confirmada, pra
   também renomear o espelho em activity_daily.review_label -- mas como
   atividade está travada aqui, isso nunca dispara nesta tela. */
function EditActivityDialog({db,row,entry,projects,clients,empresas,onClose,onSaved}:{db:SupabaseClient;row:Activity;entry:LinkedEntry|undefined;projects:Project[];clients:Client[];empresas:Empresa[];onClose:()=>void;onSaved:()=>void}){
 const [title,setTitle]=useState(entry?.descricao||row.review_label||row.context_label);
 const [detail,setDetail]=useState(entry?.detalhe||'');
 const [projectId,setProjectId]=useState(entry?.projeto_id||''),[clientId,setClientId]=useState(entry?.cliente_id||''),[empresaId,setEmpresaId]=useState(entry?.empresa_id||'');
 const [entryDate,setEntryDate]=useState(entry?.data||row.day);
 const [startTime,setStartTime]=useState(entry?.hora_inicio?timeInput(entry.hora_inicio):'');
 const [endTime,setEndTime]=useState(entry?.hora_fim?timeInput(entry.hora_fim):'');
 const minOriginal=Math.round(Number(entry?.horas_gastas??0)*60);
 const [hours,setHours]=useState(String(Math.floor(minOriginal/60))),[minutes,setMinutes]=useState(String(minOriginal%60));
 const [saving,setSaving]=useState(false),[error,setError]=useState('');
 async function save(){
  if(saving)return;
  if(!entry){setError('Não foi possível carregar o registro oficial. Atualize a lista e tente novamente.');return}
  const cleanTitle=title.trim();
  if(!cleanTitle||cleanTitle.length>160||detail.length>2000){setError('Confira o nome e a descrição do registro.');return}
  const minutosInformados=(Number(hours)||0)*60+(Number(minutes)||0);
  const manterDuracao=minutosInformados===minOriginal;
  if(!manterDuracao&&!(minutosInformados>0)){setError('Informe uma duração maior que zero.');return}
  setSaving(true);setError('');
  const marca=(t:string)=>new Date(`${entryDate}T${t}:00`).toISOString();
  // Duração e data de um registro aprovado só podem mudar pelo caminho
  // auditado (editar_registro_completo) — trava de revisão concorrente e
  // histórico em record_edit_events. Atualização direta nesses dois campos
  // é bloqueada pela trigger desde a restauração da proteção.
  const {error:rpcError}=await db.rpc('editar_registro_completo',{
   p_entry_id:row.apontamento_id,
   p_fields:{
    descricao:cleanTitle,detalhe:detail.trim()||null,data:entryDate,
    seconds:(manterDuracao?entry.horas_gastas:minutosInformados/60)*3600,
    hora_inicio:startTime?marca(startTime):null,hora_fim:endTime?marca(endTime):null,
    projeto_id:projectId||null,cliente_id:clientId||null,empresa_id:empresaId||null,
   },
   p_expected_revision:entry.record_revision,
  });
  if(rpcError){
   setSaving(false);
   setError(rpcError.code==='40001'?'Este registro recebeu alterações; atualize a lista antes de editar de novo.':(rpcError.message||'Não foi possível atualizar o registro. Tente novamente.'));
   return;
  }
  if(cleanTitle!==(entry.descricao||'').trim()){
   const {error:labelError}=await db.rpc('editar_atividade_confirmada',{
    p_apontamento_id:row.apontamento_id,p_title:cleanTitle,p_detail:detail.trim()||null,
    p_projeto_id:projectId||null,p_cliente_id:clientId||null,p_empresa_id:empresaId||null,
   });
   if(labelError){setSaving(false);setError(labelError.message||'Registro salvo, mas o rótulo de revisão não foi sincronizado.');return}
  }
  setSaving(false);
  onSaved();
 }
 return <>
  <div className="rg-scrim show" onMouseDown={onClose}/>
  <aside className="rg-drawer show" role="dialog" aria-modal="true" aria-labelledby="edit-activity-title">
   <div className="rg-drawer-head"><div className="d-eyebrow">REGISTRO</div><h3 id="edit-activity-title">Editar registro</h3></div>
   <div className="rg-form">
    <div className="rg-form-fields">
     <label className="rg-fl"><span>Atividade</span>
      <input className="rg-in" type="text" maxLength={160} disabled value={title} onChange={event=>setTitle(event.target.value)}/>
     </label>
     <div className="rg-form-row">
      <label className="rg-fl"><span>Início</span><input className="rg-in" type="time" disabled value={startTime} onChange={event=>setStartTime(event.target.value)}/></label>
      <label className="rg-fl"><span>Fim</span><input className="rg-in" type="time" disabled value={endTime} onChange={event=>setEndTime(event.target.value)}/></label>
     </div>
     <label className="rg-fl"><span>Empresa<Link to="/cadastros" className="rg-addref">+ nova</Link></span>
      <select className="rg-in" autoFocus value={empresaId} onChange={event=>setEmpresaId(event.target.value)}>
       <option value="">—</option>
       {empresas.map(empresa=><option key={empresa.id} value={empresa.id}>{empresa.nome}</option>)}
      </select>
     </label>
     <label className="rg-fl"><span>Contexto</span>
      <select className="rg-in" value={projectId} onChange={event=>setProjectId(event.target.value)}>
       <option value="">Interno</option>
       {projects.map(project=><option key={project.id} value={project.id}>{project.nome}</option>)}
      </select>
     </label>
     <label className="rg-fl"><span>Cliente<Link to="/cadastros" className="rg-addref">+ novo</Link></span>
      <select className="rg-in" value={clientId} onChange={event=>setClientId(event.target.value)}>
       <option value="">—</option>
       {clients.map(client=><option key={client.id} value={client.id}>{client.nome}</option>)}
      </select>
     </label>
     <div className="rg-form-row three">
      <label className="rg-fl"><span>Data</span><input className="rg-in" type="date" disabled value={entryDate} onChange={event=>setEntryDate(event.target.value)} required/></label>
      <label className="rg-fl"><span>Horas</span><input className="rg-in" type="number" min="0" disabled value={hours} onChange={event=>setHours(event.target.value)}/></label>
      <label className="rg-fl"><span>Minutos</span><input className="rg-in" type="number" min="0" max="59" disabled value={minutes} onChange={event=>setMinutes(event.target.value)}/></label>
     </div>
     <label className="rg-fl"><span>Descrição <i>· opcional</i></span>
      <input className="rg-in" type="text" maxLength={2000} value={detail} placeholder="Detalhes que ajudem a lembrar depois" onChange={event=>setDetail(event.target.value)}/>
     </label>
     <p className="rg-form-note">Veio da coleta do agente: atividade, horário, data e duração ficam fixos aqui. Só projeto, cliente, empresa e descrição podem mudar.</p>
     {error&&<p role="alert" className="inline-message">{error}</p>}
    </div>
    <div className="rg-drawer-actions">
     <button className="rg-btn lg" type="button" disabled={saving} onClick={onClose}>Cancelar</button>
     <button className="rg-btn lg primary" type="button" disabled={saving||!title.trim()||!entry} onClick={save}>{saving?'Salvando…':'Salvar'}</button>
    </div>
   </div>
  </aside>
 </>;
}

/* Mesmo fluxo de revisão da Fila de Revisão (V1), só que aberto a partir de
   qualquer lugar que tenha uma atividade pendente de contexto — hoje, além
   da própria fila, a lista de Registros (atividade com mais de 5 minutos
   detectados aparece lá com o ícone de revisão). Não edita um apontamento
   existente: cria um novo, via split_pending_daily_activity, igual ao
   "Registrar" da fila. */
export function PendingReviewDialog({db,row,projects,clients,empresas,onClose,onSaved}:{
 db:SupabaseClient;row:Activity;
 projects:{id:string;nome:string}[];clients:{id:string;nome:string}[];empresas:{id:string;nome:string}[];
 onClose:()=>void;onSaved:()=>void;
}){
 const labelFor=row.review_label||row.context_label;
 const available=pendingSeconds(row);
 const [title,setTitle]=useState(labelFor);
 const [description,setDescription]=useState('');
 const [entryDate,setEntryDate]=useState(row.day);
 const [entryHours,setEntryHours]=useState(String(Math.floor(available/3600)));
 const [entryMinutes,setEntryMinutes]=useState(String(Math.floor(available%3600/60)));
 const [entryStart,setEntryStart]=useState(()=>{
  if(timeInput(row.first_seen_at)===timeInput(row.last_seen_at)){
   const end=new Date(row.last_seen_at);const dayStart=new Date(end);dayStart.setHours(0,0,0,0);
   const spanSeconds=Math.min(Math.max(60,available),(end.getTime()-dayStart.getTime())/1000);
   return timeInput(new Date(end.getTime()-spanSeconds*1000).toISOString());
  }
  return timeInput(row.first_seen_at);
 });
 const [entryEnd,setEntryEnd]=useState(timeInput(row.last_seen_at));
 const [projectId,setProjectId]=useState(''),[clientId,setClientId]=useState(''),[empresaId,setEmpresaId]=useState('');
 const remember=true;
 const [saving,setSaving]=useState(false),[error,setError]=useState('');
 const requestId=useRef(crypto.randomUUID());
 const [draft,setDraft]=useState<Draft|null>(null),touched=useRef(false);
 // O rascunho pode chegar depois de a pessoa começar a digitar ou salvar.
 useEffect(()=>{
  let live=true;
  void loadDrafts(db,row.day).then(map=>{
   const found=map.get(row.context_key);
   if(!live||!found||touched.current)return;
   setTitle(tituloDe(row.review_label,found,labelFor));
   setDescription(value=>prefill(value,found.detail,touched.current));setDraft(found.detail?found:null);
  });
  return()=>{live=false};
 },[db,row.day,row.context_key]);
 async function save(){
  if(saving)return;
  touched.current=true;
  const chosenProjetoId=projectId||null,chosenClienteId=clientId||null,chosenEmpresaId=empresaId||null;
  const selectedSeconds=available;
  if(selectedSeconds<=0){
   setError('Não há tempo pendente para registrar.');return;
  }
  setSaving(true);setError('');
  const {error:saveError}=await db.rpc('split_pending_daily_activity',{
   p_day:row.day,p_target_day:row.day,p_context_key:row.context_key,p_request_id:requestId.current,
   p_title:title.trim()||labelFor,p_detail:description.trim()||null,p_seconds:selectedSeconds,
   p_inicio:timeStamp(row.day,entryStart),p_fim:timeStamp(row.day,entryEnd),
   p_projeto_id:chosenProjetoId,p_cliente_id:chosenClienteId,p_empresa_id:chosenEmpresaId,
  });
  if(saveError){setSaving(false);setError('Não foi possível registrar o tempo. Atualize a lista e tente novamente.');return}
  const destinosEscolhidos=(chosenProjetoId?1:0)+(chosenClienteId?1:0)+(chosenEmpresaId?1:0);
  if(remember&&destinosEscolhidos<=1){
   await db.rpc('upsert_context_rule',{p_context_key:row.context_key,p_projeto_id:chosenProjetoId,p_cliente_id:chosenClienteId,p_empresa_id:chosenEmpresaId});
  }
  setSaving(false);onSaved();
 }
 return <>
  <div className="rg-scrim show" onMouseDown={onClose}/>
  <aside className="rg-drawer show" role="dialog" aria-modal="true" aria-label="Revisão da atividade">
   <div className="rg-drawer-head"><div className="d-eyebrow">REVISÃO DA ATIVIDADE</div><h3>{labelFor}</h3></div>
   <div className="rg-form">
    <div className="rg-form-fields">
     <p className="rg-form-note">{duration(available)} aguardam registro. A captura original fica preservada.</p>
     <label className="rg-fl"><span>Atividade</span><input className="rg-in" value={title} disabled/></label>
     <div className="rg-form-row">
      <label className="rg-fl"><span>Início</span><input className="rg-in" type="time" value={entryStart} disabled/></label>
      <label className="rg-fl"><span>Fim</span><input className="rg-in" type="time" value={entryEnd} disabled/></label>
     </div>
     <label className="rg-fl"><span>Empresa</span>
      <select className="rg-in" value={empresaId} onChange={e=>setEmpresaId(e.target.value)}>
       <option value="">—</option>
       {empresas.map(empresa=><option key={empresa.id} value={empresa.id}>{empresa.nome}</option>)}
      </select>
     </label>
     <label className="rg-fl"><span>Projeto</span>
      <select className="rg-in" value={projectId} onChange={e=>setProjectId(e.target.value)}>
       <option value="">Interno</option>
       {projects.map(project=><option key={project.id} value={project.id}>{project.nome}</option>)}
      </select>
     </label>
     <label className="rg-fl"><span>Cliente</span>
      <select className="rg-in" value={clientId} onChange={e=>setClientId(e.target.value)}>
       <option value="">—</option>
       {clients.map(client=><option key={client.id} value={client.id}>{client.nome}</option>)}
      </select>
     </label>
     <div className="rg-form-row three">
      <label className="rg-fl"><span>Data</span><input className="rg-in" type="date" value={entryDate} disabled/></label>
      <label className="rg-fl"><span>Horas</span><input className="rg-in" type="number" value={entryHours} disabled/></label>
      <label className="rg-fl"><span>Minutos</span><input className="rg-in" type="number" value={entryMinutes} disabled/></label>
     </div>
     <label className="rg-fl"><span>Descrição <i>· opcional</i></span><textarea className="rg-in rg-textarea" rows={draft?7:3} autoFocus value={description} maxLength={2000} placeholder="Detalhes que ajudem a lembrar depois" onChange={e=>{touched.current=true;setDescription(e.target.value)}}/></label>
     {draft&&<p className="rg-form-note">{legendaRascunho(draft)}</p>}
     <p className="rg-form-note">Atividade, horário, data e duração vêm da captura e ficam fixos. Só projeto, cliente, empresa e descrição podem mudar.</p>
     {error&&<p role="alert" className="inline-message">{error}</p>}
    </div>
    <div className="rg-drawer-actions">
     <button className="rg-btn lg" type="button" disabled={saving} onClick={onClose}>Cancelar</button>
     <button className="rg-btn lg primary" type="button" disabled={saving||!title.trim()} onClick={save}>{saving?'Registrando…':'Salvar e registrar'}</button>
    </div>
   </div>
  </aside>
 </>;
}

/* Mesma ideia do PendingReviewDialog, pra um bucket V2 (captura ligada a
   projeto) em vez de um contexto V1 — usado quando "mais de 5 minutos em
   Registros" encontra uma atividade pendente que veio da captura V2 (ex.:
   o dia já tem um cronômetro de tarefa ativo, que muda a captura do dia
   inteiro pra V2). Registra o bucket inteiro de uma vez, igual ao fluxo
   simples da Fila de Revisão — sem dividir em blocos aqui. */
export function PendingReviewDialogV2({db,bucket,block,projects,clients,empresas,onClose,onSaved}:{
 db:SupabaseClient;bucket:V2Pending;block?:EvidenceBlock;
 projects:{id:string;nome:string}[];clients:{id:string;nome:string}[];empresas:{id:string;nome:string}[];
 onClose:()=>void;onSaved:()=>void;
}){
 const [detail,setDetail]=useState('');
 const [projectId,setProjectId]=useState(''),[clientId,setClientId]=useState(''),[empresaId,setEmpresaId]=useState('');
 const [saving,setSaving]=useState(false),[error,setError]=useState('');
 async function save(){
  if(saving)return;
  if(!(projectId||clientId||empresaId))return;
  setSaving(true);setError('');
  const {data:entryId,error:saveError}=await db.rpc('confirm_v2_project_activity',{
   p_bucket_id:bucket.id,p_title:bucket.review_label,
   p_projeto_id:projectId||null,p_cliente_id:clientId||null,p_empresa_id:empresaId||null,
  });
  if(saveError){setSaving(false);setError('Não foi possível registrar o tempo. Atualize a lista e tente novamente.');return}
  /* Mesmo padrão de confirmV2(): a RPC não recebe descrição, ela é gravada
     depois, direto no registro que acabou de nascer. */
  if(detail.trim()&&entryId){
   const {error:detailError}=await db.from('apontamentos').update({detalhe:detail.trim()}).eq('id',entryId);
   if(detailError){setSaving(false);setError('Tempo registrado, mas a descrição não foi salva: '+detailError.message);return}
  }
  setSaving(false);onSaved();
 }
 return <>
  <div className="rg-scrim show" onMouseDown={onClose}/>
  <aside className="rg-drawer show" role="dialog" aria-modal="true" aria-label="Revisão da atividade">
   <div className="rg-drawer-head"><div className="d-eyebrow">REVISÃO DA ATIVIDADE</div><h3>{bucket.review_label}</h3></div>
   <div className="rg-form">
    <div className="rg-form-fields">
     <p className="rg-form-note">{duration(Number(bucket.accounted_seconds))} detectados pela captura automática. Escolha o destino.</p>
     <label className="rg-fl"><span>Atividade</span><input className="rg-in" value={bucket.review_label} disabled/></label>
     <div className="rg-form-row">
      <label className="rg-fl"><span>Início</span><input className="rg-in" value={block?timeLabel(block.start_at):'Não disponível'} disabled/></label>
      <label className="rg-fl"><span>Fim</span><input className="rg-in" value={block?timeLabel(block.end_at):'Não disponível'} disabled/></label>
     </div>
     <label className="rg-fl"><span>Empresa</span>
      <select className="rg-in" value={empresaId} onChange={e=>setEmpresaId(e.target.value)}>
       <option value="">—</option>
       {empresas.map(empresa=><option key={empresa.id} value={empresa.id}>{empresa.nome}</option>)}
      </select>
     </label>
     <label className="rg-fl"><span>Projeto</span>
      <select className="rg-in" value={projectId} onChange={e=>setProjectId(e.target.value)}>
       <option value="">Selecione um projeto</option>
       {projects.map(project=><option key={project.id} value={project.id}>{project.nome}</option>)}
      </select>
     </label>
     <label className="rg-fl"><span>Cliente</span>
      <select className="rg-in" value={clientId} onChange={e=>setClientId(e.target.value)}>
       <option value="">—</option>
       {clients.map(client=><option key={client.id} value={client.id}>{client.nome}</option>)}
      </select>
     </label>
     <div className="rg-form-row three">
      <label className="rg-fl"><span>Data</span><input className="rg-in" value={new Date(`${bucket.day}T12:00:00`).toLocaleDateString('pt-BR')} disabled/></label>
      <label className="rg-fl"><span>Horas</span><input className="rg-in" value={Math.floor(Number(bucket.accounted_seconds)/3600)} disabled/></label>
      <label className="rg-fl"><span>Minutos</span><input className="rg-in" value={Math.floor(Number(bucket.accounted_seconds)%3600/60)} disabled/></label>
     </div>
     <label className="rg-fl"><span>Descrição <i>· opcional</i></span><textarea className="rg-in rg-textarea" rows={3} autoFocus value={detail} maxLength={2000} placeholder="Detalhes que ajudem a lembrar depois" onChange={e=>setDetail(e.target.value)}/></label>
     <p className="rg-form-note">O horário mostrado é encaixado (sem os intervalos em outros apps); a duração vem da captura automática. O horário salvo no registro pode variar um pouco, calculado a partir da evidência real.</p>
     {error&&<p role="alert" className="inline-message">{error}</p>}
    </div>
    <div className="rg-drawer-actions">
     <button className="rg-btn lg" type="button" disabled={saving} onClick={onClose}>Cancelar</button>
     <button className="rg-btn lg primary" type="button" disabled={saving||!(projectId||clientId||empresaId)} onClick={save}>{saving?'Registrando…':'Registrar tempo'}</button>
    </div>
   </div>
  </aside>
 </>;
}
