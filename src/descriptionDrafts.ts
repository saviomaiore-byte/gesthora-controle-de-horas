// Rascunhos de título e descrição gerados pelo agente (visíveis só ao dono).
// Servem para abrir a revisão já preenchida; nada é salvo sem registrar.
import type {SupabaseClient} from '@supabase/supabase-js';

export type Draft={context_key:string;title:string;detail:string;covered_until:string;generated_at:string};

/** Rascunhos do dia por contexto. Em qualquer falha devolve vazio: a revisão funciona sem eles. */
export async function loadDrafts(db:Pick<SupabaseClient,'rpc'>,day:string):Promise<Map<string,Draft>>{
 try{
  const {data,error}=await db.rpc('my_activity_descriptions',{p_day:day});
  if(error)return new Map();
  return new Map(((data||[]) as Draft[]).map(draft=>[draft.context_key,draft]));
 }catch{return new Map()}
}

/** O texto da pessoa vale sempre, inclusive quando ela apagou tudo. */
export const prefill=(atual:string,rascunho:string|undefined,tocado:boolean)=>tocado?atual:rascunho??atual;

/** Nome já escolhido, depois o automático, depois o da captura. */
export const tituloDe=(escolhido:string|null|undefined,draft:Draft|undefined,captura:string)=>
 escolhido||draft?.title||captura;

export const legendaRascunho=(draft:Draft)=>
 `Gerada automaticamente · atualizada às ${new Date(draft.generated_at).toLocaleTimeString('pt-BR',{hour:'2-digit',minute:'2-digit'})}`;

/** Linha de origem na lista. A descrição automática tem várias linhas e não cabe ali. */
export function textoOrigem(e:{detalhe:string|null;approval_status:string;modo:string}){
 const nota=e.detalhe?.trim();
 if(nota&&!nota.includes('\n'))return nota;
 return e.approval_status==='aprovado'?'Coleta automática':e.modo==='ponto'?'Cronômetro':'Manual';
}

export const detalheEmLinha=(detalhe:string|null|undefined)=>
 (detalhe||'').split('\n').map(linha=>linha.replace(/^- /,'').trim()).filter(Boolean).join(' · ');
