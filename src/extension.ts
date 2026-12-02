import type {Session,SupabaseClient} from '@supabase/supabase-js';
import {createWebAgentClient} from './webAgent.ts';
// Structured connection state types for clarity and debugging
export type ConnectionState =
  | 'verifying'          // Initial check or polling
  | 'needsConsent'       // Auth ok, needs privacy consent
  | 'pairing'            // Attempting pairing with agent
  | 'connected'          // Agent connected and responsive
  | 'agentUnavailable'   // Agent not responding
  | 'sessionExpired'     // Session token expired or invalid
  | 'incompatibleAccount'// Paired with different account
  | 'technicalError';    // Unclassified error

export type Connection = {
  ok: boolean;
  state: ConnectionState;
  pending: number;
  lastSyncAt?: string;
  device?: string;
  syncState?: string;
  agentStartedAt?: string;
  error?: string;
  details?: string; // Additional error context
  paired?: boolean;
  privacyConsent?: boolean;
  nativeConsent?: boolean;
  transport?: 'web'|'extension';
  credentialId?: string;
  deviceState?: string;
};
type ExtensionAPI = {
  runtime:{id?:string;getManifest:()=>{version:string};sendMessage:(message:unknown)=>Promise<Connection>};
  storage:{local:{get:(key:string|string[])=>Promise<Record<string,unknown>>;set:(value:Record<string,unknown>)=>Promise<void>;remove:(key:string)=>Promise<void>}};
};
const extension = (globalThis as typeof globalThis & {chrome?:ExtensionAPI}).chrome;
export const isExtension = Boolean(extension?.runtime?.id);
export const extensionVersion = isExtension ? extension!.runtime.getManifest().version : 'WEB';
let webClient:ReturnType<typeof createWebAgentClient>|undefined;
export function configureWebConnection(db:SupabaseClient|null,session:Session|null) {
  if(isExtension||!db)return;
  webClient??=createWebAgentClient({request:fetch,storage:localStorage,rpc:(name,args)=>db.rpc(name,args)});
  webClient.setSession(session);
}
export async function revokeWebConnection(credentialId:string) {
  if(!webClient)throw new Error('Entre na sua conta para desvincular.');
  await webClient.revoke(credentialId);
}
export const extensionAuthStorage = isExtension ? {
  async getItem(key:string) {
    const stored=await extension!.storage.local.get(key);
    if(typeof stored[key]==='string')return stored[key] as string;
    const previous=localStorage.getItem(key);
    if(previous){await extension!.storage.local.set({[key]:previous});localStorage.removeItem(key)}
    return previous;
  },
  async setItem(key:string,value:string) {
    await extension!.storage.local.set({[key]:value});
    localStorage.removeItem(key);
  },
  async removeItem(key:string) {
    await extension!.storage.local.remove(key);
    localStorage.removeItem(key);
  }
} : undefined;
const webAppUrl = (import.meta as unknown as {env?:Record<string,string>}).env?.VITE_WEB_APP_URL?.replace(/\/+$/,'');
export const agentDownloadUrl = isExtension ? `${webAppUrl}/downloads/HourCounter-Windows-0.1.13.exe` : '/downloads/HourCounter-Windows-0.1.13.exe';
export async function checkConnection(options?: {force?: boolean}):Promise<Connection> {
  if (!isExtension) {
    return webClient?.check()??{ok:false,state:'sessionExpired',pending:0,transport:'web'};
  }

  const pairingState = await getPairingState();

  // Quick pre-flight checks without waiting for agent
  if (!pairingState.paired) {
    return {
      ok: false,
      state: 'pairing',
      pending: 0,
      error: 'Agente não pareado ainda. Use o código de conexão ou autenticação automática.',
      paired: false,
      privacyConsent: pairingState.privacyConsent,
    };
  }

  if (!pairingState.privacyConsent) {
    return {
      ok: false,
      state: 'needsConsent',
      pending: 0,
      error: 'Autorize a coleta de dados do navegador para conectar.',
      paired: pairingState.paired,
      privacyConsent: false,
    };
  }

  let timer: ReturnType<typeof setTimeout> | undefined;
  try {
    const response = await Promise.race<Connection>([
      extension!.runtime.sendMessage({type: 'verify-connection', force: options?.force}),
      new Promise<Connection>((_,reject) => {
        timer = setTimeout(()=> reject(new Error('timeout after 10000ms')), 10000);
      })
    ]);

    return {
      ...response,
      paired: true,
      privacyConsent: true,
    };
  } catch (error) {
    const errorMsg = error instanceof Error ? error.message : 'Unknown error';
    const isTimeout = errorMsg.includes('timeout');

    return {
      ok: false,
      state: isTimeout ? 'agentUnavailable' : 'technicalError',
      pending: 0,
      error: isTimeout
        ? 'O agente local não respondeu no tempo limite. Verifique se está em execução.'
        : 'Erro ao conectar com o agente local.',
      details: errorMsg,
      paired: true,
      privacyConsent: true,
    };
  } finally {
    clearTimeout(timer);
  }
}
export async function getPairingState():Promise<{paired:boolean;privacyConsent:boolean}> {
  if (!isExtension) return {paired:false,privacyConsent:false};
  const state = await extension!.storage.local.get(['pairingToken','privacyConsent','privacyConsentVersion']);
  return {paired:typeof state.pairingToken==='string'&&Boolean(state.pairingToken.trim()),privacyConsent:state.privacyConsent===true&&Number(state.privacyConsentVersion)>=3};
}
export async function clearPairingAfterSignOut() {
  if (!isExtension) {webClient?.setSession(null);return;}
  await extension!.storage.local.set({pairingToken:'',privacyConsent:false});
}

export async function savePairingToken(token:string,privacyConsent:boolean) {
  if (!isExtension) throw new Error('Abra esta tela pela extensão instalada.');
  if (!privacyConsent) throw new Error('Autorize a coleta do navegador para conectar o agente.');
  const stored = await extension!.storage.local.get('pairingToken');
  const selected = token.trim() || (typeof stored.pairingToken==='string'?stored.pairingToken.trim():'');
  if (!selected) throw new Error('Informe o código de conexão.');
  await extension!.storage.local.set({pairingToken:selected,privacyConsent:true,privacyConsentVersion:3,privacyConsentAt:new Date().toISOString()});
}

export async function pairWithAccount(accessToken:string,privacyConsent:boolean):Promise<Connection> {
  if (!isExtension) return webClient?.connect(privacyConsent)??{ok:false,state:'sessionExpired',pending:0};
  if (!privacyConsent) throw new Error('Autorize a coleta do navegador para conectar o agente.');
  if (!accessToken) throw new Error('Entre na sua conta antes de conectar.');
  return extension!.runtime.sendMessage({type:'pair-with-account',accessToken,privacyConsent});
}

export type CollectionGap = {
  id:string; started_at:string; ended_at:string; seconds:number; state:string;
  suggestion?:{source:'ActivityWatch';minutes:number;contexts:string[]};
};
export type GapSummary = {
  collection_state:'collecting'|'incomplete'|'unavailable';
  observed_seconds:number;active_seconds:number;gaps:CollectionGap[];last_observed_at?:string;
};
export async function getCollectionGaps(day:string):Promise<GapSummary> {
  const unavailable:GapSummary={collection_state:'unavailable',observed_seconds:0,active_seconds:0,gaps:[]};
  if(!isExtension)return unavailable;
  try {
    return await extension!.runtime.sendMessage({type:'collection-gaps',day}) as unknown as GapSummary;
  } catch {return unavailable;}
}

export type PassiveOverlap={id:number;started_at:string;ended_at:string;seconds:number;
 foreground:string;media_title:string;media_kind:'meeting'|'video';media_session?:string};
export async function getPassiveOverlaps(day:string):Promise<PassiveOverlap[]> {
 if(!isExtension)return webClient?.passiveOverlaps(day)??[];
 try {
  const result=await extension!.runtime.sendMessage({type:'passive-overlaps',day}) as unknown as {ok:boolean;periods:PassiveOverlap[]};
  return result.ok&&Array.isArray(result.periods)?result.periods:[];
 } catch {return []}
}
export async function choosePassiveOverlap(day:string,id:number,choice:'foreground'|'media'):Promise<boolean> {
 if(!isExtension)return webClient?.choosePassiveOverlap(day,id,choice)??false;
 try {
  const result=await extension!.runtime.sendMessage({type:'choose-passive-overlap',day,id,choice}) as unknown as {ok:boolean};
  return result.ok===true;
 } catch {return false}
}

