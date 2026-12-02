import {useEffect,useState} from 'react';
import type {SupabaseClient} from '@supabase/supabase-js';
import {notifyTimerChanged} from './timerBus';

export type Tarefa={
 id:string;profile_id:string;created_by:string;titulo:string;descricao:string|null;estimado_min:number;
 data_inicio:string;prazo:string;status:'agendada'|'andamento'|'concluida';concluida_em:string|null;
 created_at:string;logado_min:number;anexos:number;
};
type Anexo={id:string;storage_key:string;nome:string;mime:string|null;url?:string};

export const STATUS_TAREFA:Record<Tarefa['status'],{rotulo:string;cls:string}>={
 agendada:{rotulo:'Agendada',cls:'violet'},andamento:{rotulo:'Em andamento',cls:'ok'},concluida:{rotulo:'Concluída',cls:''},
};
export const dataBR=(d:string)=>d.split('-').reverse().join('/');
export const horasMin=(min:number)=>`${Math.floor(min/60)}h ${String(Math.round(min%60)).padStart(2,'0')}min`;

/* Tarefas de uma pessoa com as horas já registradas (RPC tarefas_da_pessoa). */
export async function carregarTarefas(db:SupabaseClient,profileId:string){
 const {data,error}=await db.rpc('tarefas_da_pessoa',{p_profile:profileId});
 if(error)throw error;
 return ((data||[]) as Tarefa[]).map(t=>({...t,logado_min:Number(t.logado_min),anexos:Number(t.anexos)}));
}

/* Painel lateral da tarefa. Para quem recebeu a tarefa (modo "pessoa"), tem o
   botão Começar: abre o cronômetro já vinculado à tarefa — tudo o que a pessoa
   fizer a partir dali conta nela. O gestor vê os detalhes e pode concluir. */
export function TarefaDetalhe({db,tarefa,modo,cronometroRodando,onFechar,onMudou}:{
 db:SupabaseClient;tarefa:Tarefa;modo:'pessoa'|'gestor';cronometroRodando:boolean;
 onFechar:()=>void;onMudou:()=>void;
}){
 const [anexos,setAnexos]=useState<Anexo[]>([]);
 const [ocupado,setOcupado]=useState(false);
 const [erro,setErro]=useState('');

 useEffect(()=>{
  let vivo=true;
  void (async()=>{
   const {data}=await db.from('tarefa_anexos').select('id,storage_key,nome,mime').eq('tarefa_id',tarefa.id).order('created_at');
   const lista=(data||[]) as Anexo[];
   if(lista.length){
    const {data:urls}=await db.storage.from('tarefa-arquivos').createSignedUrls(lista.map(a=>a.storage_key),3600);
    const porChave=new Map((urls||[]).map(u=>[u.path,u.signedUrl]));
    lista.forEach(a=>{a.url=porChave.get(a.storage_key)||undefined});
   }
   if(vivo)setAnexos(lista);
  })();
  return()=>{vivo=false};
 },[db,tarefa.id]);

 async function comecar(){
  setOcupado(true);setErro('');
  const {error}=await db.rpc('comecar_tarefa',{p_tarefa_id:tarefa.id});
  setOcupado(false);
  if(error){setErro(error.message);return}
  notifyTimerChanged();onMudou();onFechar();
 }
 async function concluir(){
  setOcupado(true);setErro('');
  const {error}=await db.rpc('concluir_tarefa',{p_tarefa_id:tarefa.id});
  setOcupado(false);
  if(error){setErro(error.message);return}
  onMudou();onFechar();
 }

 const st=STATUS_TAREFA[tarefa.status];
 const pct=tarefa.estimado_min?Math.min(100,tarefa.logado_min/tarefa.estimado_min*100):0;
 const ehImagem=(a:Anexo)=>(a.mime||'').startsWith('image/');
 return <>
  <div className="rg-drawer-head">
   <div className="d-eyebrow">{modo==='pessoa'?'TAREFA AGENDADA PARA VOCÊ':'TAREFA'}</div>
   <h3>{tarefa.titulo}</h3>
  </div>
  <div className="tm-chips"><span className={`tm-chip ${st.cls}`}>{st.rotulo}</span></div>
  <div className="tm-facts">
   <div><small>Início</small><b>{dataBR(tarefa.data_inicio)}</b></div>
   <div><small>Prazo</small><b>{dataBR(tarefa.prazo)}</b></div>
   <div><small>Estimado</small><b>{horasMin(tarefa.estimado_min)}</b></div>
   <div><small>Registrado</small><b>{horasMin(tarefa.logado_min)}</b></div>
  </div>
  <div className={`rg-progress${tarefa.logado_min>tarefa.estimado_min?' tm-over':''}`}><i style={{width:`${pct}%`}}/></div>
  {tarefa.descricao&&<div className="rg-fl"><span>Descrição</span><div className="tm-desc">{tarefa.descricao}</div></div>}
  {anexos.length>0&&<div className="rg-fl"><span>Arquivos de inspiração</span>
   <div className="tm-files">{anexos.map(a=><a key={a.id} className="tm-file" href={a.url} target="_blank" rel="noopener noreferrer" title={a.nome}>
    {a.url&&ehImagem(a)?<img src={a.url} alt=""/>:<span><b>{(a.nome.split('.').pop()||'').toUpperCase()}</b>{a.nome}</span>}
   </a>)}</div></div>}
  {modo==='pessoa'&&tarefa.status!=='concluida'&&<p className="rg-form-note">
   {cronometroRodando?'Você já tem um cronômetro rodando. Pare o atual para começar esta tarefa.'
    :'Ao apertar Começar, o tempo a partir de agora conta como horas desta tarefa. Para parar, use o cronômetro.'}</p>}
  {modo==='gestor'&&<p className="rg-form-note">As horas registradas vêm do botão Começar que a pessoa usa ao abrir a tarefa no calendário dela.</p>}
  {erro&&<p className="grid-notice" style={{borderRadius:6,margin:0}}>{erro}</p>}
  <div className="rg-drawer-actions">
   <button className="rg-btn lg" type="button" onClick={onFechar}>Fechar</button>
   {tarefa.status!=='concluida'&&(modo==='gestor'||tarefa.logado_min>0)&&
    <button className="rg-btn lg" type="button" disabled={ocupado} onClick={()=>void concluir()}>✓ Concluir</button>}
   {modo==='pessoa'&&tarefa.status!=='concluida'&&
    <button className="rg-btn lg primary" type="button" disabled={ocupado||cronometroRodando} onClick={()=>void comecar()}>
     {ocupado?'…':'▶ Começar'}</button>}
  </div>
 </>;
}
