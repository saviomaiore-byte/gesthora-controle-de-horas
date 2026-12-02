import {useCallback,useEffect,useState} from 'react';
import type {SupabaseClient} from '@supabase/supabase-js';
import {onTimerChanged} from './timerBus';

/* Pausa do agente no servidor (migração 20261015120000): enquanto houver uma
   pausa aberta, o tempo capturado pelo agente não é contabilizado. Cronômetro
   rodando tem o mesmo efeito — a reconciliação já desconta o intervalo dele —,
   então a tela trata os dois como "agente sem contar". */
export function useAgentPause(db:SupabaseClient|null|undefined,userId:string|undefined){
 const [pausadoDesde,setPausadoDesde]=useState<string|null>(null);
 const [cronometro,setCronometro]=useState(false);
 const [ocupado,setOcupado]=useState(false);
 const [erro,setErro]=useState('');

 const carregar=useCallback(async()=>{
  if(!db||!userId)return;
  const [p,t]=await Promise.all([
   db.from('capture_pauses').select('started_at').eq('profile_id',userId).is('ended_at',null).maybeSingle(),
   db.from('apontamentos').select('id').eq('profile_id',userId).eq('status','em_andamento').limit(1),
  ]);
  /* Banco sem a migração ainda: a tabela não existe; segue sem pausa. */
  setPausadoDesde(p.error?null:(p.data?.started_at||null));
  setCronometro(!!t.data?.length);
 },[db,userId]);

 useEffect(()=>{void carregar()},[carregar]);
 useEffect(()=>onTimerChanged(()=>void carregar()),[carregar]);
 /* Outra aba pode pausar/retomar ou iniciar o cronômetro. */
 useEffect(()=>{const t=setInterval(()=>void carregar(),30000);return()=>clearInterval(t)},[carregar]);

 async function alternar(){
  if(!db)return;
  setOcupado(true);setErro('');
  const {error}=await db.rpc(pausadoDesde?'retomar_agente':'pausar_agente');
  setOcupado(false);
  if(error){
   setErro(/function|schema cache/i.test(error.message)
    ?'A pausa do agente ainda não está disponível no banco (migração pendente).'
    :error.message);
   return;
  }
  await carregar();
 }

 return {pausado:!!pausadoDesde,pausadoDesde,cronometro,ocupado,erro,alternar,disponivel:!!db&&!!userId};
}
