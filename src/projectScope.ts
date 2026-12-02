/* Vínculo automático de atividade a um projeto.
 *
 * Funciona por dois caminhos, com o mesmo contrato: dentro da extensão, por
 * mensagem interna; no site, pela ponte externa autorizada no manifesto. Em
 * ambos quem decide o instante efetivo é o agente — aqui só traduzimos
 * intenção da página e nunca inventamos estado "ativo".
 */

export type ScopeState =
 |'inactive'|'activating'|'active'|'suspended_by_timer'|'unavailable'|'error';

export type ProjectScope={
 state:ScopeState;
 projectId:string|null;
 clientId:string|null;
 sessionId:string|null;
 device:string|null;
 protocolVersion:number|null;
 startedAt:number|null;
 error?:string;
};

type Bridge={sendMessage:(...args:unknown[])=>Promise<unknown>;id?:string};
const chromeApi=(globalThis as unknown as {chrome?:{runtime?:Bridge}}).chrome;
const env=(import.meta as unknown as {env:Record<string,string>}).env;

/* Dentro da extensão `runtime.id` existe. No site ele só existe se a página
   estiver autorizada em externally_connectable, e aí é preciso o id explícito:
   presumir um id fixo quebraria em outro navegador ou canal de distribuição. */
const inExtension=Boolean(chromeApi?.runtime?.id);
const extensionId=env?.VITE_EXTENSION_ID||'';

export const scopeBridgeAvailable=Boolean(chromeApi?.runtime?.sendMessage)&&(inExtension||Boolean(extensionId));

const unavailable=(error?:string):ProjectScope=>({
 state:'unavailable',projectId:null,clientId:null,sessionId:null,device:null,
 protocolVersion:null,startedAt:null,error,
});

type AgentReply={
 ok?:boolean;state?:string;project_id?:string|null;client_id?:string|null;session_id?:string|null;
 device?:string|null;protocol_version?:number|null;started_at?:number|null;
 error?:string;details?:string;
};

function normalize(reply:AgentReply|null|undefined):ProjectScope{
 if(!reply)return unavailable();
 const estado=reply.state;
 if(estado!=='active'&&estado!=='inactive'&&estado!=='suspended_by_timer'){
  return {...unavailable(reply.error||reply.details),
          state:estado==='error'?'error':'unavailable'};
 }
 return {
  state:estado as ScopeState,
  projectId:reply.project_id??null,
  clientId:reply.client_id??null,
  sessionId:reply.session_id??null,
  device:reply.device??null,
  protocolVersion:reply.protocol_version??null,
  startedAt:reply.started_at??null,
 };
}

async function send(message:Record<string,unknown>):Promise<ProjectScope>{
 if(!scopeBridgeAvailable)return unavailable('Extensão GestHora não encontrada neste navegador.');
 try{
  const reply=inExtension
   ?await chromeApi!.runtime!.sendMessage(message)
   :await chromeApi!.runtime!.sendMessage(extensionId,message);
  return normalize(reply as AgentReply);
 }catch(e){
  return unavailable(e instanceof Error?e.message:undefined);
 }
}

/* documentId identifica esta instância da página. Sem ele, um reload pareceria
   uma aba diferente e abriria uma segunda sessão para o mesmo projeto. */
export function newDocumentId(){
 return `doc-${Math.random().toString(36).slice(2)}${Date.now().toString(36)}`;
}

export const activateProject=(projectId:string,documentId:string,clientId?:string)=>
 send({type:'project-scope-activate',projectId,documentId,clientId:clientId??null});

export const deactivateProject=(sessionId:string)=>
 send({type:'project-scope-deactivate',sessionId});

export const getProjectScope=()=>
 send({type:'project-scope-status'});
