import type {SupabaseClient} from '@supabase/supabase-js';
import {MetricCard,PageHead} from './DashboardLayout';
import {useAgentPause} from './agentPause';
import {agentDownloadUrl,extensionVersion,isExtension,type Connection} from './extension';

/* Configurações (Orbital, 23/11/2026). Mesmas informações da antiga tela
   "Extensão e conexão", reorganizadas; o pausar/retomar agente veio para cá
   quando o cartão do agente saiu do Início. */
const formatDate=(value?:string)=>value?new Date(value).toLocaleString('pt-BR'):'Ainda não registrada';

export function SettingsContent({db,userId,email,connection,checking,collectionConsent,onRefresh,onManage}:{
 db:SupabaseClient|null;userId?:string;email?:string;
 connection:Connection|null;checking:boolean;collectionConsent?:boolean;
 onRefresh:()=>void;onManage:()=>void;
}){
 const pausa=useAgentPause(db,userId);
 const conectado=!!connection?.ok;
 const sincronizacao=connection?.syncState==='online'?'Em dia':connection?.syncState==='pending'?'Aguardando envio':connection?.syncState==='error'?'Verificar erro':'Aguardando';
 const desde=pausa.pausadoDesde?new Date(pausa.pausadoDesde).toLocaleTimeString('pt-BR',{hour:'2-digit',minute:'2-digit'}):'';
 const linhas:[string,string][]=[
  ['Conta',email||'Login pendente'],
  [isExtension?'Coleta do navegador':'Registro de aplicativos',collectionConsent?'Autorizado':'Aguardando autorização'],
  ['Navegador',navigator.userAgent.includes('Edg/')?'Microsoft Edge':'Chromium'],
  ['Computador',connection?.device||'Não identificado'],
  ['Sincronização',sincronizacao],
  ['Versão',extensionVersion],
 ];

 return <>
  <PageHead
   eyebrow="AGENTE · CONEXÃO · CONTA"
   title="Configurações"
   subtitle="Estado do agente deste computador, da sincronização e da sua conta."
   action={<button type="button" className="d-btn ghost" onClick={onRefresh}>{checking?'Verificando…':'Atualizar status'}</button>}
  />
  <div className="d-grid d-metrics">
   <MetricCard icon="clock" label="Agente local" value={connection===null?'Verificando…':conectado?(pausa.pausado?'Pausado':'Conectado'):'Sem conexão'} detail="Estado deste computador"/>
   <MetricCard icon="review" label="Fila pendente" value={connection===null?'—':String(connection.pending)} detail="Eventos aguardando envio"/>
   <MetricCard icon="trend" label="Última sincronização" value={connection?.lastSyncAt?new Date(connection.lastSyncAt).toLocaleTimeString('pt-BR',{hour:'2-digit',minute:'2-digit'}):'—'} detail={formatDate(connection?.lastSyncAt)}/>
  </div>

  <div className="o-settings">
   <section className="d-card d-pad" aria-label="Este computador">
    <div className="d-panelhead">
     <h2>Este computador</h2>
     <span className={`d-status${conectado?'':' off'}`}><i className="d-dot"/><span>{conectado?(pausa.pausado?'Pausado':'Conectado'):'Sem conexão'}</span></span>
    </div>
    <dl className="o-rows">
     {linhas.map(([rotulo,valor])=><div key={rotulo}><dt>{rotulo}</dt><dd title={valor}>{valor}</dd></div>)}
    </dl>
    {conectado&&pausa.pausado&&<p className="o-settings-note">Pausado desde {desde}: o tempo capturado pelo agente não vira hora até você retomar.</p>}
    {conectado&&!pausa.pausado&&pausa.cronometro&&<p className="o-settings-note">Cronômetro em andamento: o tempo do agente nesse período não é contado, para não haver horas em dobro.</p>}
    <div className="o-settings-actions">
     {conectado
      ?pausa.disponivel&&<button type="button" className={`d-btn${pausa.pausado?'':' ghost'}`} disabled={pausa.ocupado} onClick={()=>void pausa.alternar()}>
        {pausa.ocupado?'…':pausa.pausado?'Retomar agente':'Pausar agente'}
       </button>
      :<a className="d-btn" href={agentDownloadUrl} target="_blank" rel="noopener noreferrer">Instalar agente Windows</a>}
     <button type="button" className="d-btn ghost" onClick={onManage}>Gerenciar conexão</button>
    </div>
    {connection?.error&&<p className="o-alert" role="alert">{connection.error}</p>}
    {pausa.erro&&<p className="o-alert" role="alert">{pausa.erro}</p>}
   </section>

   <section className="d-card d-pad" aria-label="Como conectar">
    <div className="d-panelhead"><h2>Como conectar</h2></div>
    <ol className="o-steps">
     <li>
      <span className="o-step-n" aria-hidden="true">1</span>
      <div><b>Instale o agente Windows</b><small>Uma instalação por computador.</small></div>
      <a className="d-btn ghost" href={agentDownloadUrl} target="_blank" rel="noopener noreferrer">Baixar</a>
     </li>
     <li>
      <span className="o-step-n" aria-hidden="true">2</span>
      <div><b>Entre no GestHora</b><small>Use sua conta pelo site e autorize este computador.</small></div>
     </li>
     <li>
      <span className="o-step-n" aria-hidden="true">3</span>
      <div><b>Autorize a coleta</b><small>A conexão é confirmada pelo agente local.</small></div>
     </li>
    </ol>
    <p className="o-settings-note">A fila local mantém até 3.000 eventos. Mantenha o agente em execução para sincronizar regularmente.</p>
   </section>
  </div>
 </>;
}
