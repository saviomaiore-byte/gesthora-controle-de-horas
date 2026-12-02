import {lazy,Suspense,useCallback,useEffect,useRef,useState} from 'react';
import type {FormEvent} from 'react';
import {createClient,type Session} from '@supabase/supabase-js';
import {Link,useLocation,useNavigate} from 'react-router-dom';
import {accessDecision} from './access';
import {senhaVazada,SenhaVazadaError,mensagemSenhaRecusada} from './passwordBreach';
import {GridEffects,useReveals} from './GridEffects';
import {GridChrome} from './GridTicker';
import {GridLanding,Mark,SectionLabel} from './GridLanding';
import {DashboardLayout,AgentPanel,MetricCard,PageHead} from './DashboardLayout';
import {type ColorTheme,readColorTheme,writeColorTheme,applyColorTheme,nextColorTheme} from './colorTheme';
import {RecordsContent} from './RecordsContent';
import {RefsContent} from './RefsContent';
import {ObrigacoesContent} from './ObrigacoesContent';
import {PainelContent} from './PainelContent';
import {CalendarioContent} from './CalendarioContent';
import {NotasContent} from './NotasContent';
import {AdminUsersContent} from './AdminUsersContent';
import {TeamContent,TeamMemberContent} from './TeamContent';
import {PerfilContent} from './PerfilContent';
import {ProjectsContent} from './ProjectsContent';
import {ProjectDetailContent} from './ProjectDetailContent';
import {ProjectClientDetailContent} from './ProjectClientDetailContent';
import {HomeContent} from './HomeContent';
import {SettingsContent} from './SettingsContent';
import {EquipamentosContent} from './EquipamentosContent';
import {agentDownloadUrl,checkConnection,clearPairingAfterSignOut,configureWebConnection,revokeWebConnection,extensionAuthStorage,extensionVersion,isExtension,pairWithAccount,type Connection} from './extension';
const DayDashboard=lazy(()=>import('./DayDashboard').then(module=>({default:module.DayDashboard})));
const env=(import.meta as unknown as {env:Record<string,string>}).env;
const db=env.VITE_SUPABASE_URL&&env.VITE_SUPABASE_PUBLISHABLE_KEY?createClient(env.VITE_SUPABASE_URL,env.VITE_SUPABASE_PUBLISHABLE_KEY,{auth:{detectSessionInUrl:!isExtension,storage:extensionAuthStorage,autoRefreshToken:!isExtension}}):null;
type Profile={id:string;full_name:string;active:boolean;role:string};
type AuthMode='login'|'signup'|'reset'|'password';
const navigation=[['/','Início']];
const formatDate=(value?:string)=>value?new Date(value).toLocaleString('pt-BR'):'Ainda não registrada';

export function GridApp(){
  const location=useLocation(),navigate=useNavigate(),path=location.pathname;
  const [session,setSession]=useState<Session|null>(null),[authReady,setAuthReady]=useState(!db);
  const [profile,setProfile]=useState<Profile|null>(null),[profileReady,setProfileReady]=useState(false),[profileError,setProfileError]=useState('');
  const [connection,setConnection]=useState<Connection|null>(null),[checking,setChecking]=useState(false);
  const [connectionReadyFor,setConnectionReadyFor]=useState<string|null>(null);
  const [modal,setModal]=useState(false),[mode,setMode]=useState<AuthMode>('login'),[recovery,setRecovery]=useState(false);
  const [email,setEmail]=useState(''),[password,setPassword]=useState(''),[fullName,setFullName]=useState(''),[privacyConsent,setPrivacyConsent]=useState(false),[busy,setBusy]=useState(false),[message,setMessage]=useState('');
  const [profileRetry,setProfileRetry]=useState(0);
  const [motionPaused,setMotionPaused]=useState(false);
  const [theme,setTheme]=useState<ColorTheme>(readColorTheme);
  // nextColorTheme e puro, entao serve direto como updater: React pode
  // reinvocar o updater (StrictMode faz isso), e efeito colateral ali seria
  // aplicado mais de uma vez. Atributo e storage ficam no efeito abaixo.
  const cycleTheme=useCallback(()=>setTheme(nextColorTheme),[]);
  // O valor que o storage ja tem. Guardar "primeira execucao" nao basta: o
  // StrictMode monta o efeito duas vezes e a segunda gravaria o padrao,
  // persistindo uma preferencia que o visitante nunca escolheu.
  const themeWritten=useRef(theme);
  useEffect(()=>{
    // O script de index.html ja pintou o atributo; isto cobre a extensao e
    // qualquer montagem em que o <html> nao tenha passado por ele.
    applyColorTheme(theme);
    if(themeWritten.current===theme) return;
    themeWritten.current=theme;
    writeColorTheme(theme);
  },[theme]);
  const dialog=useRef<HTMLDialogElement>(null),lastRequirements=useRef(''),connectionRequest=useRef<Promise<Connection>|null>(null),autoPair=useRef({token:'',at:0}),pendingShowModal=useRef(false);
  const userId=session?.user.id;
  const collectionConsent=isExtension?connection?.privacyConsent:connection?.nativeConsent;
  const [confirmUnlink,setConfirmUnlink]=useState(false);
  const connectionRevision=useRef(0);
  const invalidateConnection=useCallback(()=>{connectionRevision.current++;connectionRequest.current=null;setChecking(false)},[]);
  // A chave inclui authReady/profileReady porque a tela de espera retorna antes
  // da landing: sem isso o observador rodaria com o DOM ainda vazio e as seções
  // [data-reveal] ficariam em opacity:0 para sempre.
  useReveals(`${path}:${authReady}:${profileReady}`);
  const refreshConnection=useCallback(async(force?:boolean)=>{
    // If operation already in flight, return existing promise
    if(connectionRequest.current)return connectionRequest.current;
    const revision=connectionRevision.current;
    setChecking(true);
    // force flag allows manual reconnect to bypass auto-retry intervals (handled in extension.ts/background.js)
    const request=force?checkConnection({force:true}):checkConnection();
    connectionRequest.current=request;
    try{const result=await request;if(revision===connectionRevision.current)setConnection(result);return result}finally{if(connectionRequest.current===request){setChecking(false);connectionRequest.current=null}}
  },[]);
  useEffect(()=>{
    if(isExtension)return;
    let live=true;
    setConnectionReadyFor(null);
    invalidateConnection();
    configureWebConnection(db,session);
    void refreshConnection().then(()=>{if(live)setConnectionReadyFor(session?.user.id??null)}).catch(()=>{});
    return()=>{live=false};
  },[session?.user.id,session?.access_token,refreshConnection,invalidateConnection]);
  useEffect(()=>{
    if(connection?.deviceState==='revoked')setPrivacyConsent(false);
  },[connection?.deviceState]);
  useEffect(()=>{
    let cancelled=false,timer:ReturnType<typeof setTimeout>;
    const poll=async()=>{await refreshConnection();if(!cancelled)timer=setTimeout(poll,30000)};
    void poll();return()=>{cancelled=true;clearTimeout(timer)};
  },[refreshConnection]);
  useEffect(()=>{
    if(!db)return;
    let live=true,authChanged=false;
    // Supabase's invite/recovery magic-link redirect carries a `type` param in the URL hash
    // (type=invite or type=recovery), separate from the onAuthStateChange event name (which
    // fires SIGNED_IN for an invite-accept, not PASSWORD_RECOVERY). Read it once here, before
    // detectSessionInUrl consumes it, so an invited user also lands in the password-set flow.
    const hashParams=new URLSearchParams(window.location.hash.replace(/^#/,''));
    const linkType=hashParams.get('type');
    if(linkType==='invite'||linkType==='recovery'){setRecovery(true);setMode('password');setModal(true)}
    const {data:{subscription}}=db.auth.onAuthStateChange((event,next)=>{
      if(!live||event==='INITIAL_SESSION')return;
      authChanged=true;setSession(next);setAuthReady(true);
      if(event==='PASSWORD_RECOVERY'){setRecovery(true);setMode('password');setModal(true)}
    });
    db.auth.getSession().then(({data,error})=>{if(live){if(!authChanged)setSession(data.session);setAuthReady(true);if(error)setMessage('Não foi possível restaurar a sessão. Entre novamente.')}}).catch(()=>{if(live){setAuthReady(true);setMessage('Não foi possível consultar a sessão. Tente novamente.')}});
    return()=>{live=false;subscription.unsubscribe()};
  },[]);
  useEffect(()=>{
    if(!isExtension||!authReady||!session)return;
    const consent=privacyConsent||connection?.privacyConsent===true;
    if(!consent)return;
    const now=Date.now(),last=autoPair.current;
    if(last.token===session.access_token&&(connection?.ok||now-last.at<30000))return;
    autoPair.current={token:session.access_token,at:now};
    void pairWithAccount(session.access_token,true).then(setConnection).catch(()=>{});
  },[authReady,session?.access_token,privacyConsent,connection?.privacyConsent,connection?.ok,connection?.lastSyncAt]);
  useEffect(()=>{
    let live=true;setProfile(null);setProfileReady(false);setProfileError('');
    if(!db||!userId){setProfileReady(true);return}
    Promise.resolve(db.from('profiles').select('id,full_name,role,active').eq('id',userId).single()).then(({data,error})=>{if(!live)return;if(error)throw error;setProfile(data);setProfileReady(true)}).catch(()=>{if(live){setProfileReady(true);setProfileError('Não foi possível verificar seu perfil. Tente novamente.')}});
    return()=>{live=false};
  },[userId,profileRetry]);
  useEffect(()=>{
    if(path==='/recuperar-senha'){setMode('reset');setModal(true)}
    else if(path==='/nova-senha'){setMode('password');setModal(true)}
    else if(path==='/login'){setMode('login');setModal(true)}
    window.scrollTo({top:0,behavior:'instant'});
  },[path]);
  useEffect(()=>{
    // Espere tambem a primeira consulta da conexao antes de decidir pelo modal.
    // A conexao ainda nao foi consultada apos o reload. Nao interprete esse
    // estado desconhecido como falta de consentimento e abra o dialogo.
    if(!authReady||!profileReady||(session&&(!connection||(!isExtension&&connectionReadyFor!==userId))))return;

    const requirements=`${session?'account':'login'}:${collectionConsent?'consented':'pending'}`;
    if(requirements!==lastRequirements.current){
      lastRequirements.current=requirements;
      // Open modal if: no session (need login) OR has session but no privacy consent
      if(!session||(!collectionConsent&&!privacyConsent))setModal(true);
      else if(!recovery&&mode==='login')setModal(false);
    }
  },[authReady,profileReady,session,connection,connectionReadyFor,collectionConsent,privacyConsent,recovery,mode,userId]);
  // Modal timing fix: ensure showModal() is called when dialog element exists
  // Use useLayoutEffect to run after DOM mutations but before paint
  useEffect(()=>{
    if(!modal)return;
    const node=dialog.current;
    if(!node){
      // Dialog not mounted yet - mark that we need to show it when it mounts
      pendingShowModal.current=true;
      return;
    }
    pendingShowModal.current=false;
    const previous=document.activeElement as HTMLElement|null;
    node.showModal();
    const overflow=document.body.style.overflow;
    document.body.style.overflow='hidden';
    return()=>{node.close();document.body.style.overflow=overflow;previous?.focus()};
  },[modal,path,authReady,profileReady]);

  // Second effect: retry showModal if dialog was not mounted during first effect
  useEffect(()=>{
    if(!pendingShowModal.current||!dialog.current)return;
    pendingShowModal.current=false;
    const node=dialog.current;
    const previous=document.activeElement as HTMLElement|null;
    node.showModal();
    const overflow=document.body.style.overflow;
    document.body.style.overflow='hidden';
    return()=>{node.close();document.body.style.overflow=overflow;previous?.focus()};
  });
  // Separate handlers for different modal intentions
  function openLoginModal(){setMode('login');setMessage('');setModal(true)}
  function openAccountModal(){setMode('login');setMessage('');setModal(true);setPassword('')}
  // Backward compat alias
  const openConnect=openLoginModal;

  function closeConnect(){setModal(false);setPassword('');if(['/login','/recuperar-senha','/nova-senha'].includes(path))navigate('/',{replace:true})}
  async function submitAuth(event:FormEvent){
    event.preventDefault();if(!db||busy)return;setBusy(true);setMessage('');
    try{
      if(mode==='reset'){
        const base=isExtension?(env.VITE_WEB_APP_URL||'http://localhost:5173'):window.location.origin;
        const {error}=await db.auth.resetPasswordForEmail(email,{redirectTo:new URL('/nova-senha',base).href});if(error)throw error;
        setMessage('Se o e-mail estiver cadastrado, você receberá as instruções para redefinir a senha.');
      }else if(mode==='password'){
        if(!recovery)throw new Error('Solicite um novo link de recuperação.');
        const vazada=await senhaVazada(password);if(vazada)throw new SenhaVazadaError(vazada);
        const {error}=await db.auth.updateUser({password});if(error)throw error;setPassword('');setRecovery(false);setMode('login');navigate('/',{replace:true});setMessage('Senha atualizada.');if(connection?.ok)setModal(false);
      }else if(mode==='signup'){
        const base=isExtension?(env.VITE_WEB_APP_URL||window.location.origin):window.location.origin;
        const vazada=await senhaVazada(password);if(vazada)throw new SenhaVazadaError(vazada);
        const {error}=await db.auth.signUp({email,password,options:{emailRedirectTo:new URL('/',base).href,data:{nome:fullName.trim()}}});if(error)throw error;
        setPassword('');setFullName('');setMode('login');setMessage('Cadastro recebido. Confira seu e-mail para confirmar a conta e depois entre normalmente.');
      }else{const {error}=await db.auth.signInWithPassword({email,password});if(error)throw error;setPassword('');setMessage('Conta conectada.');}
    }catch(error){
      // 'login' stays generic (revealing the real Supabase message here would
      // let an attacker enumerate which emails have accounts). 'password' and
      // 'reset' show the real cause: expired/used recovery tokens and weak
      // passwords are common, user-actionable, and carry no account-enum risk.
      const detail=error instanceof Error?error.message:'';
      // A rejected password (breached or too weak) reveals nothing about which
      // accounts exist, so signup and password modes show the real reason.
      const recusada=mode==='login'?null:mensagemSenhaRecusada(error);
      if(recusada)setMessage(recusada);
      else if(mode==='login')setMessage('Não foi possível entrar. Confira seu e-mail e senha.');
      else if(mode==='signup')setMessage('Não foi possível criar a conta. Tente novamente.');
      else if(mode==='password')setMessage(detail?`Não foi possível salvar a nova senha: ${detail}`:'Não foi possível salvar a nova senha. Solicite um novo link.');
      else setMessage(detail?`Não foi possível concluir: ${detail}`:'Não foi possível concluir. Solicite um novo link ou tente novamente.');
    }
    finally{setBusy(false)}
  }
  async function pairAccount(){
    if(!session||busy)return;setBusy(true);setMessage('');
    invalidateConnection();const revision=connectionRevision.current;
    try{
      const result=await pairWithAccount(session.access_token,privacyConsent||collectionConsent===true);
      if(revision!==connectionRevision.current)return;
      setConnection(result);
      setMessage(result.ok?'Agente conectado com sua conta.':result.error||'Não foi possível conectar o agente.');
    }catch(error){setMessage(error instanceof Error?error.message:'Não foi possível conectar.')}
    finally{setBusy(false)}
  }
  async function signOut(){
    if(!db||busy)return;setBusy(true);
    invalidateConnection();
    try{const {error}=await db.auth.signOut({scope:'local'});if(error)throw error;await clearPairingAfterSignOut();setConnection(null);setPrivacyConsent(false);setProfile(null);navigate('/');setMode('login');setModal(true);setMessage('')}
    catch{setMessage('Não foi possível sair. Tente novamente.');setModal(true)}finally{setBusy(false)}
  }
  async function unlinkComputer(){
    if(!connection?.credentialId||busy)return;
    setBusy(true);setMessage('');
    invalidateConnection();const revision=connectionRevision.current;
    try{
      await revokeWebConnection(connection.credentialId);
      if(revision!==connectionRevision.current)return;
      setPrivacyConsent(false);setConfirmUnlink(false);
      setConnection({ok:false,state:'needsConsent',pending:0,transport:'web',deviceState:'revoked'});
      setMessage('');
    }catch(error){setMessage(error instanceof Error?error.message:'Não foi possível desvincular.')}
    finally{setBusy(false)}
  }
  const profileCurrent=Boolean(profile&&profile.id===userId);
  const decision=accessDecision(Boolean(session),profileCurrent?profile:null,path);
  const activeAccount=profileCurrent&&profile?.active;
  const landing=['/','/login','/recuperar-senha','/nova-senha'].includes(path);
  const dashboardRoutes=['/minha-conta','/registros','/historico','/extensao','/ajuda','/administracao','/projetos','/cadastros','/obrigacoes','/painel','/calendario','/notas','/relatorios','/metas','/equipe','/perfil','/equipamentos'];
  /* /projetos/:id nao entra na lista de rotas exatas; o id vem do caminho.
     /projetos/:id/clientes/:clienteId é um nivel abaixo, mesma logica. */
  const projetoDetalheBruto=path.startsWith('/projetos/')?path.slice('/projetos/'.length):'';
  const [projetoDetalhe,clienteDetalhe]=projetoDetalheBruto.includes('/clientes/')
   ?projetoDetalheBruto.split('/clientes/')
   :[projetoDetalheBruto,''];
  /* /equipe/:id — a pessoa da equipe aberta no painel. */
  const equipeDetalhe=path.startsWith('/equipe/')?path.slice('/equipe/'.length).split('/')[0]:'';
  const isOnDashboardRoute=dashboardRoutes.includes(path)||Boolean(projetoDetalhe)||Boolean(equipeDetalhe);
  const firstName=profile?.full_name?.split(' ')[0]||'';
  const accountView=mode==='login'&&Boolean(session);
  const agentStatus=checking?'Verificando…':connection?.ok?'Conectado':connection?.deviceState==='revoked'?'Vínculo revogado':connection?.state==='agentUnavailable'?'Agente indisponível':'Aguardando conexão';

  /* Redirect authenticated users from landing to dashboard */
  useEffect(()=>{
    if(activeAccount&&path==='/')navigate('/minha-conta',{replace:true});
  },[activeAccount,path,navigate]);

  /* ── Auth Modal (shared between layouts) ── */
  const modalElement=modal?<dialog ref={dialog} className="grid-dialog grid-corner" aria-labelledby="connection-title" onCancel={event=>{event.preventDefault();closeConnect()}} onClick={event=>{if(event.target===event.currentTarget){const r=event.currentTarget.getBoundingClientRect();if(event.clientX<r.left||event.clientX>r.right||event.clientY<r.top||event.clientY>r.bottom)closeConnect()}}}>
    <div className="grid-window-bar"><span><span className="grid-dots">● ● ●</span> {accountView?'CONTA E AGENTE':'ACESSO À CONTA'}</span><button className="grid-close" aria-label="Fechar janela" onClick={closeConnect}>×</button></div>
    <div className="grid-dialog-heading"><small>{accountView?'SEU ACESSO':'BEM-VINDO AO GESTHORA'}</small><h2 id="connection-title">{mode==='reset'?'Recuperar acesso':mode==='password'?'Nova senha':mode==='signup'?'Criar conta':accountView?'Conta e conexão':'Entre no GestHora'}</h2>
    <p className="grid-dialog-intro">{accountView?'Veja sua conta e o estado do agente neste computador.':mode==='login'?'Acesse sua conta para acompanhar e revisar seu tempo.':mode==='signup'?'Informe seus dados para começar.':'Cuide do acesso à sua conta GestHora.'}</p></div>
    {!authReady?<p role="status">Verificando sua sessão…</p>:mode==='password'&&!recovery?<div className="grid-notice">Link indisponível ou expirado. <button onClick={()=>{setMode('reset');setMessage('')}}>Solicitar novo link</button></div>:!session||mode!=='login'?<form onSubmit={submitAuth} className="grid-form">
      {!db&&<p className="grid-notice">O acesso à conta ainda não está configurado nesta instalação. Consulte o administrador.</p>}
      {mode==='signup'&&<label>SEU NOME<input autoFocus type="text" autoComplete="name" minLength={2} value={fullName} onChange={e=>setFullName(e.target.value)} placeholder="Como devemos chamar você?" required/></label>}
      {mode!=='password'&&<label>E-MAIL<input autoFocus={mode!=='signup'} type="email" autoComplete="username" value={email} onChange={e=>setEmail(e.target.value)} placeholder="voce@exemplo.com" required/></label>}
      {mode!=='reset'&&<label>{mode==='password'?'NOVA SENHA':'SENHA'}<input type="password" autoComplete={mode==='login'?'current-password':'new-password'} minLength={mode==='login'?undefined:8} value={password} onChange={e=>setPassword(e.target.value)} required placeholder="••••••••"/></label>}
      <button className="grid-primary" disabled={!db||busy} type="submit">{busy?'AGUARDE…':mode==='reset'?'ENVIAR INSTRUÇÕES':mode==='password'?'SALVAR SENHA':mode==='signup'?'CRIAR CONTA':'ENTRAR NA CONTA ↗'}</button>
      {/* Cadastro público desligado no Supabase Auth em 19/11/2026 (pentest Fase 5):
          contas novas entram por convite em Administração. */}
      <div className="grid-auth-links">
      <button className="grid-text-button" type="button" onClick={()=>{setMode(mode==='login'?'reset':'login');setMessage('');setPassword('');setFullName('')}}>{mode==='login'?'Esqueci minha senha':'Voltar para entrar'}</button></div>
    </form>:<div className="grid-account"><span className="grid-account-mark" aria-hidden="true">✓</span><div><small>CONTA AUTENTICADA</small><strong>{session.user.email}</strong>{profileError&&<p role="alert">{profileError}</p>}</div><button className="grid-text-button" disabled={busy} onClick={signOut}>Sair da conta</button></div>}
    {accountView&&<section className="grid-pairing"><div className="grid-pairing-title"><div><small>AGENTE LOCAL</small><h3>Este computador</h3></div><span className={`grid-agent-status ${connection?.ok?'is-connected':connection?.deviceState==='revoked'?'is-revoked':''}`}>{agentStatus}</span></div>
      {connection?.ok?<p className="grid-pairing-lead">O agente está ativo e acompanha o tempo neste computador.{connection.device?` Dispositivo: ${connection.device}.`:''}</p>:<>
        <p className="grid-pairing-lead">{connection?.deviceState==='revoked'?'A autorização deste computador foi revogada. Autorize novamente para voltar a registrar.':connection?.state==='agentUnavailable'?'Não foi possível encontrar o agente. Verifique se ele está aberto ou instale pela página Início.':'Autorize a coleta e conecte o agente para acompanhar seu tempo.'}</p>
        {!collectionConsent&&<label className="grid-consent"><input type="checkbox" checked={privacyConsent} onChange={e=>setPrivacyConsent(e.target.checked)} disabled={busy}/><span>{isExtension?'Autorizo registrar o domínio, o caminho da página ativa (sem parâmetros nem fragmentos, exceto o número do chat no Komunic), o título da aba e os horários para revisar meu tempo.':'Autorizo registrar aplicativos, títulos de janelas e tempo ativo neste computador para revisar meu tempo.'}</span></label>}
        <button className="grid-pairing-action" type="button" onClick={()=>void pairAccount()} disabled={busy||checking||!(privacyConsent||collectionConsent)}>{busy?'Conectando…':checking?'Verificando conexão…':isExtension?'Conectar extensão':'Conectar este computador'}</button>
        {(privacyConsent||collectionConsent)&&connection?.error&&<p className="grid-pairing-error" role="status">{connection.error}</p>}
      </>}
      {!isExtension&&<p className="grid-pairing-help">O agente continua sincronizando com o navegador fechado. Para registrar domínio e aba ativa, use a extensão opcional.</p>}
      {!isExtension&&connection?.credentialId&&<div className="grid-danger-zone">
        <small>GERENCIAR VÍNCULO</small><p>Sair do site mantém o agente ativo. Desvincule para interromper novos envios deste computador.</p>
        {confirmUnlink?<div className="grid-unlink-confirm"><p>Desvincular este computador?</p><button className="grid-unlink-action" disabled={busy} onClick={()=>void unlinkComputer()}>Confirmar desvinculação</button><button className="grid-text-button" disabled={busy} onClick={()=>setConfirmUnlink(false)}>Cancelar</button></div>:<button className="grid-text-button grid-unlink-trigger" disabled={busy} onClick={()=>setConfirmUnlink(true)}>Desvincular computador</button>}
      </div>}
    </section>}
    {message&&<p className="grid-notice" role="status">{message}</p>}
    <div className="grid-dialog-bottom"><button className="grid-text-button" onClick={closeConnect}>{accountView?'Voltar ao painel':'Explorar sem entrar'} →</button><span>GestHora / {extensionVersion}</span></div>
  </dialog>:null;

  /* A landing pública piscava ao abrir: a rota inicial é '/', e ela renderizava
     enquanto a sessão era restaurada — só depois o efeito acima redirecionava
     para o dashboard. Enquanto não se sabe se há conta, não se mostra nenhum
     dos dois layouts. */
  /* Loading shown while restoring auth/profile, even if session exists */
  if(landing&&(!authReady||(session&&!profileReady))){
    return <div className="hc-dashboard d-boot"><p role="status">Carregando…</p></div>;
  }

  /* Guard: unauthenticated users trying to access dashboard routes redirect to landing */
  if(isOnDashboardRoute&&!activeAccount){
    if(!authReady||!profileReady||(session&&!profileCurrent&&!profileError)){
      return <div className="hc-dashboard d-boot"><p role="status">Carregando…</p></div>;
    }
    if(!session){
      // Not authenticated - redirect to landing with replacement history
      window.history.replaceState(null, '', '/');
      return <GridLanding connection={connection} signedIn={false} onConnect={openConnect} onDay={()=>navigate('/minha-conta',{replace:true})}/>;
    }
  }

  /* ═══ Dashboard Layout (authenticated routes) ═══ */
  if(isOnDashboardRoute){
    const today=new Date().toLocaleDateString('pt-BR',{weekday:'long',day:'2-digit',month:'short'}).replace('.','').toUpperCase();
    return <DashboardLayout
      db={db}
      userId={userId}
      isAdmin={profileCurrent&&profile?.role==='admin'}
      isGestor={profileCurrent&&(profile?.role==='admin'||profile?.role==='manager')}
      theme={theme}
      onCycleTheme={cycleTheme}
      connection={connection}
      checking={checking}
      signedIn={Boolean(session)}
      firstName={firstName}
      onConnect={openConnect}
      onSignOut={signOut}
      onRefreshConnection={()=>void refreshConnection()}
    >
      {/* ── Auth/access checks ── */}
      {!authReady||session&&(!profileReady||profile&&!profileCurrent)
        ?<div style={{padding:'60px 20px',textAlign:'center',color:'var(--muted)'}}>Verificando seu acesso…</div>
        :!session
        ?<div style={{padding:'60px 20px',textAlign:'center'}}>
          <h1>Conecte sua conta</h1>
          <p className="d-sub">Entre na sua conta para acompanhar e revisar seu tempo.</p>
          <button className="d-btn" onClick={openConnect} style={{marginTop:16}}>ENTRAR NA CONTA</button>
        </div>
        :profileError
        ?<div style={{padding:'40px 20px',textAlign:'center'}}>
          <h2>Não foi possível carregar</h2>
          <p className="d-sub">{profileError}</p>
          <button className="d-btn" onClick={()=>setProfileRetry(value=>value+1)}>Tentar novamente</button>
        </div>
        :decision!=='allow'
        ?<div style={{padding:'40px 20px',textAlign:'center'}}>
          <h1>Acesso não autorizado</h1>
          <p className="d-sub">{decision==='inactive'?'Seu perfil precisa estar ativo. Consulte o administrador.':'Seu perfil não permite acessar esta área.'}</p>
          <button className="d-btn" onClick={signOut}>Sair da conta</button>
        </div>

        /* ── Início (Home) ── */
        :path==='/minha-conta'
        ?<>
          {/* Início Orbital: a data e o título ficam no painel do dia. */}
          <HomeContent db={db!} userId={userId!} connection={connection} checking={checking} onRefreshConnection={()=>void refreshConnection(true)} onConnect={openConnect}/>
        </>

        /* ── Registros (apontamentos confirmados) ── */
        :path==='/registros'
        /* O cabeçalho fica dentro do RecordsContent: Exportar e Novo registro
           dependem do estado da lista. */
        ?<RecordsContent db={db!} userId={userId!}/>

        /* ── Relatórios (Meu dia) ── */
        :path==='/relatorios'
        ?<>
          {/* Relatórios Orbital: o título é o próprio cabeçalho do relatório do dia. */}
          {connection&&!connection.ok&&<p className="grid-notice" style={{marginTop:0,marginBottom:12,borderRadius:8}}>O agente local está desconectado. <button onClick={()=>void refreshConnection(true)}>Tentar reconectar</button></p>}
          <Suspense fallback={<p role="status" style={{color:'var(--muted)',fontSize:11}}>Carregando suas atividades…</p>}>
            <div className="grid-dashboard"><DayDashboard key={`${userId}:relatorios`} db={db!} userId={userId!} firstName={firstName} presentation="report"/></div>
          </Suspense>

        </>

        /* ── Histórico ── */
        :path==='/historico'
        ?<>
          <PageHead
            eyebrow="TEMPO EM PERSPECTIVA"
            title="Histórico."
            subtitle="Consulte dias e resumos de períodos encerrados."
            action={<Link to="/minha-conta" className="d-date">← VISÃO GERAL</Link>}
          />
          <div className="d-grid d-cols">
            <section className="d-card d-pad">
              <div className="d-panelhead"><h2>Resumo por dia</h2><small>SEMANA</small></div>
              {connection&&!connection.ok&&<p className="grid-notice" style={{marginTop:0,marginBottom:12,borderRadius:8}}>O agente local está desconectado. <button onClick={()=>void refreshConnection(true)}>Tentar reconectar</button></p>}
              <Suspense fallback={<p role="status" style={{color:'var(--muted)',fontSize:11}}>Carregando histórico…</p>}>
                <div className="grid-dashboard"><DayDashboard key={`${userId}:historico`} db={db!} userId={userId!} firstName={firstName}/></div>
              </Suspense>
              <p className="d-note">Períodos reais vêm da sua conta.</p>
            </section>
            <section className="d-card d-pad">
              <div className="d-panelhead"><h2>Esta semana</h2><small>RESUMO</small></div>
              <div className="d-line"><div><b>Tempo registrado</b><small>Confirmado por você</small></div><b style={{font:'9px var(--mono)',color:'#bdccce'}}>—</b></div>
              <div className="d-line"><div><b>Dias com atividade</b><small>Registro detectado</small></div><b style={{font:'9px var(--mono)',color:'#bdccce'}}>—</b></div>
              <div className="d-line"><div><b>Aguardando revisão</b><small>Fora do total oficial</small></div><span className="d-tag warn">PENDENTE</span></div>
            </section>
          </div>
        </>

        /* ── Extensão ── */
        :path==='/extensao'
        ?<SettingsContent db={db} userId={userId} email={session?.user.email} connection={connection} checking={checking}
          collectionConsent={collectionConsent} onRefresh={()=>void refreshConnection()} onManage={openConnect}/>

        /* ── Ajuda ── */
        :path==='/ajuda'
        ?<>
          <PageHead
            eyebrow="PRIVACIDADE · FLUXO · PERGUNTAS"
            title="Ajuda e privacidade."
            subtitle="Informações para revisar seu tempo com confiança."
          />
          <div className="d-grid d-cols">
            <section className="d-card d-pad d-faq">
              <div className="d-panelhead"><h2>Perguntas frequentes</h2><small>GUIA DO PRODUTO</small></div>
              <details open><summary>As horas detectadas já são oficiais?</summary><p>Não. Atividades detectadas são sugestões. Você revisa e confirma antes de transformá-las em registros.</p></details>
              <details><summary>O que a extensão envia?</summary><p>Domínio, caminho da página ativa, título da aba, navegador, horário e tipo do evento. No Komunic, também o número do chat aberto. Conteúdo, credenciais, os demais parâmetros da URL e fragmentos não são enviados. O título da aba pode conter informações da página.</p></details>
              <details><summary>O que acontece se o agente ficar indisponível?</summary><p>A extensão mantém uma fila local limitada e tenta sincronizar novamente quando a conexão retorna.</p></details>
              <details><summary>Posso fechar esta tela?</summary><p>Após vincular pelo site, o agente continua sincronizando em segundo plano. A extensão é opcional para coletar domínio e aba ativa.</p></details>
              <details><summary>Como consulto dias anteriores?</summary><p>Abra Histórico e escolha uma data com registros disponíveis.</p></details>
            </section>
            <section className="d-card d-pad">
              <div className="d-panelhead"><h2>Seu controle</h2><span className="d-tag">PRIVACIDADE</span></div>
              <div className="d-line"><div><b>Você decide o que vira registro</b><small>Detectados aguardam revisão.</small></div><span style={{color:'var(--cyan)'}}>✓</span></div>
              <div className="d-line"><div><b>Contexto transparente</b><small>Consulte o que a extensão coleta.</small></div><span style={{color:'var(--cyan)'}}>✓</span></div>
              <div className="d-line"><div><b>Fila local</b><small>Eventos aguardam durante quedas.</small></div><span style={{color:'var(--cyan)'}}>✓</span></div>
              <p className="d-note">Conteúdo final seguirá as regras e os textos atuais do produto.</p>
            </section>
          </div>
        </>

        /* ── Detalhe do cliente dentro do projeto ── */
        :projetoDetalhe&&clienteDetalhe
        ?<ProjectClientDetailContent db={db!} userId={userId!} projetoId={projetoDetalhe} clienteId={clienteDetalhe}/>

        /* ── Detalhe do projeto ── */
        :projetoDetalhe
        ?<ProjectDetailContent db={db!} userId={userId!} projetoId={projetoDetalhe}/>

        /* ── Projetos ── */
        :path==='/projetos'
        ?<>
          <PageHead eyebrow="ORGANIZAÇÃO" title="Seus projetos" subtitle="Cada trabalho, no seu ritmo. Só você enxerga os seus projetos."/>
          <ProjectsContent db={db!} userId={userId!}/>
        </>

        /* ── Cadastros (empresas e clientes) ── */
        :path==='/cadastros'
        ?<>
          <PageHead eyebrow="ORGANIZAÇÃO" title="Empresas e clientes." subtitle="Veja todos os cadastros da equipe; edite ou exclua apenas os que você criou (ou, se for admin, qualquer um)."/>
          <RefsContent db={db!} userId={userId!} isAdmin={profileCurrent&&profile?.role==='admin'} podeGerenciarObrigacoes={profileCurrent&&(profile?.role==='admin'||profile?.role==='manager')}/>
        </>

        /* ── Obrigações ── */
        :path==='/obrigacoes'
        ?<>
          <PageHead eyebrow="OPERAÇÃO" title="Obrigações." subtitle="Acompanhe eventos de obrigação por cliente, com prazo e status."/>
          <ObrigacoesContent db={db!} userId={userId!}/>
        </>

        /* ── Painel ── */
        :path==='/painel'
        ?<>
          <PageHead eyebrow="GESTÃO" title="Painel." subtitle="O que precisa de atenção agora: atrasados, vencendo hoje e sem apontamento."/>
          <PainelContent db={db!} userId={userId!}/>
        </>

        /* ── Calendário ── */
        :path==='/calendario'
        ?<>
          <PageHead eyebrow="OPERAÇÃO" title="Calendário." subtitle="Eventos de obrigação por vencimento — arraste pra reagendar."/>
          <CalendarioContent db={db!} userId={userId!}/>
        </>

        /* ── Metas ── */
        :path==='/metas'
        ?<>
          <PageHead eyebrow="ACOMPANHAMENTO" title="Metas." subtitle="Defina metas de tempo e acompanhe seu progresso."/>
          <section className="d-card d-pad">
            <div className="d-panelhead"><h2>Suas metas</h2><small>EM BREVE</small></div>
            <p style={{color:'var(--muted)',fontSize:11,lineHeight:1.6}}>As metas de horas serão configuradas aqui. Acompanhe seu ritmo em Início.</p>
          </section>
        </>

        /* ── Notas ── */
        :path==='/notas'
        ?<>
          <PageHead eyebrow="PESSOAL" title="Notas." subtitle="Suas anotações pessoais — só você enxerga."/>
          <NotasContent db={db!} userId={userId!}/>
        </>

        /* ── Equipe (gestor/admin) e Meu perfil ── */
        :path==='/equipe'
        ?<TeamContent db={db!}/>
        :equipeDetalhe
        ?<TeamMemberContent db={db!} userId={userId!} pessoaId={equipeDetalhe}/>
        :path==='/perfil'
        ?<PerfilContent db={db!} userId={userId!} onAtualizado={()=>setProfileRetry(value=>value+1)}/>

        /* ── Equipamentos (só administradores) ── */
        :path==='/equipamentos'
        ?(profileCurrent&&profile?.role==='admin'
          ?<EquipamentosContent db={db!}/>
          :<PageHead eyebrow="ACESSO RESTRITO" title="Equipamentos" subtitle="Esta área é exclusiva de administradores."/>)

        /* ── Administração ── */
        :path==='/administracao'
        ?<>
          <PageHead eyebrow="GESTÃO" title="Administração." subtitle="Usuários e papéis da equipe."/>
          <AdminUsersContent db={db!} userId={userId!}/>
        </>
        :null
      }
      {modalElement}
    </DashboardLayout>;
  }

  /* ═══ Landing / Grid Layout (public pages) ═══ */
  return <div className="grid-app" data-motion={motionPaused?'paused':'running'}><GridEffects paused={motionPaused} theme={theme}/><a className="grid-skip" href="#main-content">Pular para o conteúdo</a>
    <GridChrome connection={connection} signedIn={Boolean(session)} paused={motionPaused} onToggleMotion={()=>setMotionPaused(value=>!value)}>
    <header className="grid-header"><div className="grid-header-inner"><Link to="/" className="grid-brand" aria-label="GestHora — Início">GEST<b>HORA</b></Link><nav aria-label="Menu principal">{navigation.map(([url,label])=><Link key={url} to={url} aria-current={path===url?'page':undefined}>{label}</Link>)}{activeAccount&&profile?.role==='admin'&&<Link to="/administracao" aria-current={path==='/administracao'?'page':undefined}>Administração</Link>}</nav><button className="grid-primary grid-header-cta" onClick={openConnect}>{session?'MINHA CONTA':'CONECTAR'} <span>↗</span></button></div></header>
    </GridChrome>
    <main id="main-content" tabIndex={-1}>
      {landing&&<GridLanding connection={connection} signedIn={Boolean(session)} onConnect={openConnect} onDay={()=>navigate('/minha-conta')}/>}
      {!landing&&!isOnDashboardRoute&&<div className="grid-container grid-empty"><h1>PÁGINA NÃO ENCONTRADA</h1><Link to="/" className="grid-button">VOLTAR AO INÍCIO</Link></div>}
    </main>
    <footer className="grid-footer grid-container"><div className="grid-section-label"><span>SISTEMA: <b>GestHora {extensionVersion}</b></span><span>{connection?.ok?'AGENTE CONECTADO':'CONEXÃO PENDENTE'} — END OF LINE</span></div><div className="grid-footer-links"><div><small>GestHora</small><Link to="/">Início</Link><Link to="/minha-conta">Meu dia</Link></div><div><small>SEU TRABALHO</small><Link to="/historico">Histórico</Link><Link to="/minha-conta">Revisar atividades</Link></div><div><small>CONEXÃO</small><Link to="/extensao">Status da extensão</Link><button onClick={openConnect}>Minha conta</button></div><div><small>RECURSOS</small><Link to="/ajuda">Como funciona</Link><Link to="/ajuda">Privacidade</Link></div></div><div className="grid-footer-brand"><Link to="/" className="grid-logo"><Mark/> GESTHORA</Link><span>SEU TEMPO. EM UM SÓ LUGAR.</span><small>AGENTE GestHora / NAVEGADOR / REVISÃO</small></div><div className="grid-footer-bottom"><span>GRID YEAR {new Date().getFullYear()} · MAIORE & GUILDA</span><span>FEITO PARA O SEU RITMO</span></div></footer>
    {modalElement}
  </div>;
}
