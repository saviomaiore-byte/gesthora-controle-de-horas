import {useCallback,useEffect,useState} from 'react';
import type {SupabaseClient} from '@supabase/supabase-js';
import {Link} from 'react-router-dom';
import {notifyTimerChanged,onTimerChanged} from './timerBus';

type Rodando={
 id:string;descricao:string|null;hora_inicio:string;
 projeto_id:string|null;evento_id:string|null;projetos:{nome:string}|null;
};

const clock=(s:number)=>[Math.floor(s/3600),Math.floor(s/60)%60,Math.floor(s)%60]
 .map(n=>String(n).padStart(2,'0')).join(':');

/* Indicador persistente do cronômetro: aparece em qualquer página enquanto
   houver um em andamento, para a pessoa não esquecer a atividade aberta.
   O tempo vem do início gravado no servidor (agora - início), não de uma soma
   de ticks — assim ele continua correto depois de recarregar a página ou de a
   aba ficar oculta, quando o navegador limita os temporizadores. */
export function GlobalTimer({db,userId,currentProjectId}:{db:SupabaseClient;userId:string;currentProjectId?:string}){
 const [rodando,setRodando]=useState<Rodando|null>(null);
 const [agora,setAgora]=useState(Date.now());
 const [ocupado,setOcupado]=useState(false);
 const [erro,setErro]=useState('');

 const carregar=useCallback(async()=>{
  const {data}=await db.from('apontamentos')
   .select('id,descricao,hora_inicio,projeto_id,evento_id,projetos(nome)')
   .eq('profile_id',userId).eq('status','em_andamento').maybeSingle();
  setRodando((data||null) as unknown as Rodando|null);
 },[db,userId]);

 useEffect(()=>{void carregar()},[carregar]);

 /* Reage na hora a um cronômetro iniciado ou parado em outra tela, em vez de
    esperar a reconsulta periódica. */
 useEffect(()=>onTimerChanged(()=>void carregar()),[carregar]);

 /* Reconsulta periódica: o cronômetro pode ter sido iniciado ou parado em
    outra aba, e o indicador precisa acompanhar. */
 useEffect(()=>{
  const t=setInterval(()=>void carregar(),30000);
  return()=>clearInterval(t);
 },[carregar]);

 useEffect(()=>{
  if(!rodando)return;
  const t=setInterval(()=>setAgora(Date.now()),1000);
  return()=>clearInterval(t);
 },[rodando]);

 async function parar(){
  if(!rodando)return;
  setOcupado(true);setErro('');
  const {error}=rodando.projeto_id
   ?await db.rpc('stop_project_timer',{p_entry_id:rodando.id})
   :await db.rpc('finalizar_apontamento',{apontamento_id:rodando.id});
  setOcupado(false);
  if(error){setErro(error.message);return}
  notifyTimerChanged();
  await carregar();
 }

 /* A página do próprio projeto já mostra o cronômetro no card de métrica;
    mostrar o indicador global ali também duplicaria a informação. */
 if(!rodando||rodando.projeto_id===currentProjectId)return null;

 const decorrido=clock(Math.max(0,(agora-new Date(rodando.hora_inicio).getTime())/1000));
 const titulo=rodando.descricao?.trim()||'Atividade sem descrição';

 return <aside className="d-globaltimer" role="status" aria-label="Cronômetro em andamento">
  <i className="d-dot" aria-hidden="true"/>
  <div className="d-globaltimer-info">
   {rodando.projeto_id
    ?<Link to={`/projetos/${rodando.projeto_id}`} title={titulo}>{titulo}</Link>
    :<span title={titulo}>{titulo}</span>}
   <small>{rodando.projetos?.nome||'Sem projeto'}</small>
  </div>
  <strong>{decorrido}</strong>
  <button className="d-btn" disabled={ocupado} onClick={()=>void parar()}>
   {ocupado?'…':'Parar'}
  </button>
  {erro&&<em>{erro}</em>}
 </aside>;
}
