import React, {type ReactNode, useCallback, useEffect, useRef, useState} from 'react';
import {Link, useLocation} from 'react-router-dom';
import type {SupabaseClient} from '@supabase/supabase-js';
import type {Connection} from './extension';
import {agentDownloadUrl, extensionVersion} from './extension';
import {GlobalTimer} from './GlobalTimer';
import {useAgentPause} from './agentPause';
import {Avatar,useAvatarUrls} from './avatars';
import {type ColorTheme, THEME_LABELS, nextColorTheme} from './colorTheme';

/* ── Theme Toggle ── */
export function ThemeToggle({theme, onCycle, className = 'd-headicon'}: {
  theme: ColorTheme;
  onCycle: () => void;
  className?: string;
}) {
  const label = `Tema atual: ${THEME_LABELS[theme]}. Próximo: ${THEME_LABELS[nextColorTheme(theme)]}`;
  return (
    // Quatro estados, não dois: aria-pressed descreveria mal o controle.
    <button className={className} aria-label={label} title={label} onClick={onCycle}>
      <svg viewBox="0 0 24 24" aria-hidden="true">
        <circle cx="12" cy="12" r="4" />
        <path d="M12 2v2m0 16v2M4.93 4.93l1.42 1.42m11.3 11.3 1.42 1.42M2 12h2m16 0h2M4.93 19.07l1.42-1.42m11.3-11.3 1.42-1.42" />
      </svg>
    </button>
  );
}

/* ── Robot Mascot ── desenho e animação em RobotMascot.tsx/robot.css */
export {RobotMascot} from './RobotMascot';

/* ── Metric Icon SVGs ── */
function ClockIcon() {
  return (
    <svg viewBox="0 0 40 40" aria-hidden="true">
      <circle cx="20" cy="22" r="12" />
      <path d="M20 10V6m-4 0h8m-4 10v7l5 3" />
      <path d="M29 12l3-3" />
    </svg>
  );
}
function ReviewIcon() {
  return (
    <svg viewBox="0 0 40 40" aria-hidden="true">
      <rect x="9" y="7" width="22" height="27" rx="3" />
      <path d="M15 14h10m-10 6h10m-10 6h6" />
      <circle cx="29" cy="29" r="7" fill="#0c181d" />
      <path d="M29 25v5m0 3h.01" />
    </svg>
  );
}
function TrendIcon() {
  return (
    <svg viewBox="0 0 40 40" aria-hidden="true">
      <path d="M7 31h27M10 27l8-9 6 5 9-13" />
      <path d="M26 10h7v7" />
    </svg>
  );
}

/* ── Navigation Icons ── */
function HomeIcon() {
  return <svg viewBox="0 0 24 24" aria-hidden="true"><path d="m3 10 9-7 9 7M5.5 9v11h13V9M9.5 20v-7h5v7" /></svg>;
}
function RecordsIcon() {
  return <svg viewBox="0 0 24 24" aria-hidden="true"><rect x="4" y="4" width="16" height="16" rx="2" /><path d="M8 8h8M8 12h8M8 16h5" /></svg>;
}
function FolderIcon() {
  return <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M3 7h7l2 2h9v10a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z" /><path d="M3 7V5a2 2 0 0 1 2-2h5l2 2" /></svg>;
}
function ChartIcon() {
  return <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M4 19V5M4 19h17" /><rect x="7" y="12" width="3" height="5" rx=".5" /><rect x="13" y="8" width="3" height="9" rx=".5" /><rect x="19" y="5" width="2" height="12" rx=".5" /></svg>;
}
function TargetIcon() {
  return <svg viewBox="0 0 24 24" aria-hidden="true"><circle cx="12" cy="12" r="9" /><circle cx="12" cy="12" r="5" /><circle cx="12" cy="12" r="1" /></svg>;
}
function SettingsIcon() {
  return <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 3.5 14 5l2.5-.2 1 2.3 2.2 1.2-.5 2.4 1 2.2-1.8 1.8-.2 2.5-2.4.8-1.4 2.1-2.4-.7-2.3.7-1.4-2.1-2.4-.8-.2-2.5-1.8-1.8 1-2.2-.5-2.4 2.2-1.2 1-2.3L10 5z" /><circle cx="12" cy="12" r="3" /></svg>;
}
function ShieldIcon() {
  return <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 3.5 19 6.5v5c0 5-3 8.5-7 9.5-4-1-7-4.5-7-9.5v-5z" /><path d="m8.5 12 2.3 2.3L15.5 9.5" /></svg>;
}
function ObrigacoesIcon() {
  return <svg viewBox="0 0 24 24" aria-hidden="true"><rect x="4" y="3" width="16" height="18" rx="2" /><path d="M8 7h8M8 11h8M8 15h5" /><path d="m15.5 17.5 1.5 1.5 3-3" /></svg>;
}
function PainelIcon() {
  return <svg viewBox="0 0 24 24" aria-hidden="true"><rect x="3" y="3" width="8" height="8" rx="1.5" /><rect x="13" y="3" width="8" height="5" rx="1.5" /><rect x="13" y="10" width="8" height="11" rx="1.5" /><rect x="3" y="13" width="8" height="8" rx="1.5" /></svg>;
}
function CalendarioIcon() {
  return <svg viewBox="0 0 24 24" aria-hidden="true"><rect x="3" y="4" width="18" height="17" rx="2" /><path d="M3 9h18M8 2v4M16 2v4" /></svg>;
}
function TeamIcon() {
  return <svg viewBox="0 0 24 24" aria-hidden="true"><circle cx="9" cy="8" r="3" /><path d="M3.5 19c.4-3 2.4-4.6 5.5-4.6s5.1 1.6 5.5 4.6" /><circle cx="17" cy="9" r="2.4" /><path d="M15.5 14.6c2.6-.3 4.6 1 5 3.9" /></svg>;
}
function NotaIcon() {
  return <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M7 3h10a2 2 0 0 1 2 2v14l-5-3-5 3V5a2 2 0 0 1 2-2z" /></svg>;
}

/* ── Toast Hook ── */
let toastTimer: ReturnType<typeof setTimeout>;
function useToast() {
  const [message, setMessage] = useState('');
  const show = useCallback((text: string) => {
    setMessage(text);
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => setMessage(''), 2300);
  }, []);
  return {message, show};
}

/* ── Navigation Config ── */
type NavItem = {path: string; label: string; icon: () => React.ReactElement};
function buildNavItems(isAdmin: boolean, isGestor = false): NavItem[] {
  /* Projetos, Cadastros, Calendário e Administração ficam fora do menu por
     enquanto (pedido de 23/11/2026). As rotas continuam funcionando; para
     voltar a mostrar, reincluir os itens (Administração só com isAdmin). */
  return [
    {path: '/minha-conta', label: 'Início', icon: HomeIcon},
    {path: '/registros', label: 'Registros', icon: RecordsIcon},
    {path: '/relatorios', label: 'Relatórios', icon: ChartIcon},
    /* Equipamentos: só administradores (pedido de 23/11/2026). */
    ...(isAdmin ? [{path: '/equipamentos', label: 'Equipamentos', icon: ShieldIcon}] : []),
    /* Painel da equipe: só gestor e administrador. */
    ...(isGestor ? [{path: '/equipe', label: 'Equipe', icon: TeamIcon}] : []),
    {path: '/extensao', label: 'Configurações', icon: SettingsIcon},
  ];
}
/* Itens ocultos do menu (rotas ativas): /projetos e /cadastros (FolderIcon),
   /calendario (CalendarioIcon), /administracao (ShieldIcon, só admin). */

/* ── Main Layout ── */
export interface DashboardLayoutProps {
  db?: SupabaseClient | null;
  userId?: string;
  isAdmin?: boolean;
  isGestor?: boolean;
  connection: Connection | null;
  checking: boolean;
  signedIn: boolean;
  firstName: string;
  onConnect: () => void;
  onSignOut: () => void;
  onRefreshConnection: () => void;
  theme: ColorTheme;
  onCycleTheme: () => void;
  children: ReactNode;
}

export function DashboardLayout({
  db,
  userId,
  isAdmin = false,
  isGestor = false,
  connection,
  checking,
  signedIn,
  firstName,
  onConnect,
  onSignOut,
  onRefreshConnection,
  children,
}: DashboardLayoutProps) {
  const location = useLocation();
  const path = location.pathname;
  const toast = useToast();
  const isConnected = connection?.ok ?? false;
  /* A página do projeto já mostra seu próprio card de cronômetro; o indicador
     global só precisa aparecer nas outras telas, senão duplica a informação. */
  /* Só o id: a pasta do cliente (/projetos/:id/clientes/:cid) também tem o card. */
  const currentProjectId = path.startsWith('/projetos/') ? path.slice('/projetos/'.length).split('/')[0] : undefined;

  return (
    <div className="hc-dashboard">
      {/* ── Topo: marca, menu em pílulas, agente e conta (Orbital) ── */}
      <header className="d-top">
        <Link to="/minha-conta" className="o-pill d-brand" aria-label="GestHora — Início">
          <i className="o-brand-dot" aria-hidden="true" />
          <span>Gest<b>Hora</b></span>
        </Link>
        <nav className="d-nav" aria-label="Navegação principal">
          {buildNavItems(isAdmin, isGestor).map(item => {
            const active = path === item.path || (item.path === '/minha-conta' && path === '/') || (item.path !== '/minha-conta' && path.startsWith(`${item.path}/`));
            return (
              <Link key={item.path} to={item.path} className={active ? 'on' : ''} aria-current={active ? 'page' : undefined}>
                {item.label}
              </Link>
            );
          })}
        </nav>
        <div className="d-topctrl">
          <button
            type="button"
            className={`o-pill o-agent${isConnected ? '' : ' off'}`}
            onClick={onConnect}
            title="Conexão e conta"
          >
            <i className="d-dot" aria-hidden="true" />
            <span>{checking && !connection ? 'Verificando agente…' : isConnected ? 'Agente conectado' : 'Agente desconectado'}</span>
          </button>
          <Link to="/perfil" className="o-account" aria-label={`Meu perfil${firstName ? ` — ${firstName}` : ''}`} title="Meu perfil">
            {db && userId
              ? <AccountAvatar db={db} userId={userId} firstName={firstName} />
              : <span aria-hidden="true">{firstName?.charAt(0).toLocaleUpperCase('pt-BR') || 'U'}</span>}
          </Link>
        </div>
      </header>

      {/* ── Main Content ── */}
      <div className="d-main">
        <main className="d-content">
          {children}
        </main>
        <p className="o-foot">GestHora · versão {extensionVersion}</p>
      </div>

      {db&&userId&&<GlobalTimer db={db} userId={userId} currentProjectId={currentProjectId}/>}

      {/* ── Toast ── */}
      <div className={`d-toast${toast.message ? ' show' : ''}`} role="status">
        {toast.message}
      </div>
    </div>
  );
}

/* Foto da conta no rodapé do menu (ou a inicial, sem foto). */
/* Busca à parte e tolera falha: a foto nunca bloqueia o carregamento da conta.
   Recarrega quando a pessoa salva o perfil (evento disparado em PerfilContent). */
function AccountAvatar({db, userId, firstName}: {db: SupabaseClient; userId: string; firstName: string}) {
  const [avatarKey, setAvatarKey] = useState<string | null>(null);
  useEffect(() => {
    let vivo = true;
    const carregar = () => void db.from('profiles').select('avatar_key').eq('id', userId).maybeSingle()
      .then(({data, error}) => { if (vivo && !error) setAvatarKey((data as {avatar_key?: string | null} | null)?.avatar_key ?? null); });
    carregar();
    window.addEventListener('hc-perfil-atualizado', carregar);
    return () => { vivo = false; window.removeEventListener('hc-perfil-atualizado', carregar); };
  }, [db, userId]);
  const urls = useAvatarUrls(db, [avatarKey]);
  return <Avatar id={userId} nome={firstName || 'U'} url={avatarKey ? urls[avatarKey] : undefined} size={30} />;
}

/* ── Agent Panel (reused across pages) ── */
export function AgentPanel({
  connection,
  checking,
  onRefreshConnection,
  onConnect,
  db,
  userId,
}: {
  connection: Connection | null;
  checking: boolean;
  onRefreshConnection: () => void;
  onConnect: () => void;
  /* Com db/userId o card ganha o botão de pausar/retomar o agente. */
  db?: SupabaseClient | null;
  userId?: string;
}) {
  const isConnected = connection?.ok ?? false;
  const pausa = useAgentPause(db, userId);
  const desde = pausa.pausadoDesde
    ? new Date(pausa.pausadoDesde).toLocaleTimeString('pt-BR', {hour: '2-digit', minute: '2-digit'})
    : '';
  return (
    <section className="d-card d-pad d-agent">
      <div className="d-panelhead" style={{marginBottom: 0}}>
        <h2>Seu agente local</h2>
        <span className={`d-status${isConnected ? '' : ' off'}`}>
          <i className="d-dot" />
          <span>{checking ? 'Verificando...' : isConnected ? 'Conectado' : 'Sem conexão'}</span>
        </span>
      </div>
      <div className="d-agentbody">
        <div className="d-agentcopy">
          <b>{!isConnected ? 'Aguardando conexão.' : pausa.pausado ? 'Agente pausado.' : pausa.cronometro ? 'Cronômetro em andamento.' : 'Agente respondendo.'}</b>
          <p>
            {!isConnected
              ? connection?.error||'Autorize a conexão para verificar o agente local.'
              : pausa.pausado
              ? `Desde ${desde}, o tempo capturado pelo agente não vira hora. Retome quando quiser voltar a registrar automaticamente.`
              : pausa.cronometro
              ? 'Enquanto o cronômetro roda, o tempo do agente nesse período não é contado — sem horas em dobro.'
              : 'O agente deste computador está respondendo. Você mantém o controle dos registros.'}
          </p>
          {isConnected
            ? <div style={{display:'flex',gap:8,flexWrap:'wrap'}}>
                {pausa.disponivel&&<button className={`d-btn${pausa.pausado ? '' : ' ghost'}`} disabled={pausa.ocupado} onClick={() => void pausa.alternar()}>
                  {pausa.ocupado ? '…' : pausa.pausado ? '▶ Retomar agente' : '❚❚ Pausar agente'}
                </button>}
                <button className="d-btn ghost" onClick={onRefreshConnection}>Ver conexão</button>
              </div>
            : <div style={{display:'flex',gap:8,flexWrap:'wrap'}}>
                <a className="d-btn" href={agentDownloadUrl} target="_blank" rel="noopener noreferrer" style={{textDecoration:'none',textAlign:'center'}}>Instalar agente Windows</a>
                <button className="d-btn ghost" onClick={onConnect}>Configurar conexão</button>
              </div>
          }
          {pausa.erro&&<p className="grid-notice" style={{borderRadius:6,margin:'8px 0 0'}}>{pausa.erro}</p>}
        </div>
        {/* Mascote fora do visual Orbital (decisão de 23/11/2026); RobotMascot
            segue exportado acima para voltar se for pedido. */}
      </div>
      <div className="d-agentfoot">
        <span>Fila local</span>
        <b>{connection === null ? '...' : `${connection.pending} eventos`}</b>
        <span>Verificação</span>
        <b>{checking ? 'agora' : 'agora'}</b>
      </div>
    </section>
  );
}

/* ── Metric Card ── */
export function MetricCard({
  icon,
  label,
  value,
  detail,
}: {
  icon: 'clock' | 'review' | 'trend';
  label: string;
  value: string;
  detail: string;
}) {
  const IconComponent = icon === 'clock' ? ClockIcon : icon === 'review' ? ReviewIcon : TrendIcon;
  return (
    <article className="d-card d-metric">
      <span className="d-metric-icon"><IconComponent /></span>
      <label>{label}</label>
      <strong>{value}</strong>
      <small>{detail}</small>
    </article>
  );
}

/* ── Confirm Dialog ── */
export type ConfirmOptions = {
  title?: string;
  message: ReactNode;
  confirmLabel?: string;
  cancelLabel?: string;
  danger?: boolean;
};

export function useConfirm() {
  const [state, setState] = useState<(ConfirmOptions & {resolve: (value: boolean) => void}) | null>(null);
  const confirm = useCallback((options: ConfirmOptions) => new Promise<boolean>(resolve => {
    setState({...options, resolve});
  }), []);
  const close = useCallback((value: boolean) => {
    setState(current => {
      current?.resolve(value);
      return null;
    });
  }, []);
  useEffect(() => {
    if (!state) return;
    const onKey = (event: KeyboardEvent) => { if (event.key === 'Escape') close(false); };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [state, close]);
  const dialog = state && (
    <div className="d-confirm-backdrop" role="presentation" onMouseDown={() => close(false)}>
      <section className="d-confirm-dialog" role="alertdialog" aria-modal="true" aria-label={state.title || 'Confirmação'} onMouseDown={event => event.stopPropagation()}>
        {state.title && <h3>{state.title}</h3>}
        <p>{state.message}</p>
        <div className="d-confirm-actions">
          <button className="d-btn ghost" autoFocus onClick={() => close(false)}>{state.cancelLabel || 'Cancelar'}</button>
          <button className={state.danger ? 'd-btn danger' : 'd-btn'} onClick={() => close(true)}>{state.confirmLabel || 'Confirmar'}</button>
        </div>
      </section>
    </div>
  );
  return {confirm, dialog};
}

/* ── Page Header ── */
export function PageHead({
  eyebrow,
  title,
  subtitle,
  action,
}: {
  eyebrow: string;
  title: string;
  subtitle: string;
  action?: ReactNode;
}) {
  return (
    <div className="d-head">
      <div>
        <div className="d-eyebrow">{eyebrow}</div>
        <h1>{title}</h1>
        <p className="d-sub">{subtitle}</p>
      </div>
      {action}
    </div>
  );
}
