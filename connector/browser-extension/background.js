const ENDPOINT = 'http://127.0.0.1:5601/v1/browser-event';
const PING_ENDPOINT = 'http://127.0.0.1:5601/v1/ping';
const PAIR_ENDPOINT = 'http://127.0.0.1:5601/v1/pair';
const GAPS_ENDPOINT = 'http://127.0.0.1:5601/v1/collection-gaps';
const PASSIVE_ENDPOINT = 'http://127.0.0.1:5601/v1/passive-overlaps';
const SCOPE_BASE = 'http://127.0.0.1:5601/v1/project-scope/';
const SCOPE_KEY = 'projectScope';
// Origens autorizadas a falar com a extensao a partir de uma pagina web.
// Precisa casar com externally_connectable do manifesto; conferir a origem aqui
// tambem, porque confiar so no manifesto deixaria um iframe de outra origem
// passar pela checagem do navegador em alguns cenarios.
const SITE_ORIGINS = ['https://app.exemplo.com.br'];
const SUPABASE_URL = 'https://SEU-PROJETO.supabase.co';
const SUPABASE_KEY = 'sb_publishable_SUA_CHAVE';
const AUTH_STORAGE_KEY = 'sb-SEU-PROJETO-auth-token';
const HEARTBEAT_ALARM = 'hour-counter-heartbeat';
const QUEUE_KEY = 'pendingEvents';
const MAX_PENDING = 3000;
const MAX_FLUSH_PER_RUN = 250;
// 3: inclui o número do chat do Komunic (novo aceite em 25/11/2026).
const PATH_CONSENT_VERSION = 3;
let flushPromise = null;
let authorizationPromise = null;
let lastAuthorizationAt = 0;
let lastAuthorizationSucceeded = false;
const mediaFrames = new Map();
const MEDIA_TTL_MS = 25000;

function mediaForTab(tabId) {
  const now = Date.now();
  let selected = null;
  for (const [key, state] of mediaFrames) {
    if (now - state.seenAt > MEDIA_TTL_MS) {
      mediaFrames.delete(key);
      continue;
    }
    if (state.tabId !== tabId) continue;
    if (!selected || state.kind === 'meeting') selected = state;
  }
  return selected;
}

function browserName() {
  return navigator.userAgent.includes('Edg/') ? 'edge' : 'chrome';
}

const AI_CONVERSATION_PROVIDERS = {
  'claude.ai': 'claude', 'www.claude.ai': 'claude',
  'chatgpt.com': 'gpt', 'www.chatgpt.com': 'gpt'
};

// Only a provider id plus the conversation path segment are hashed here;
// the full URL never leaves this function, let alone the browser.
async function conversationId(parsedUrl) {
  const provider = AI_CONVERSATION_PROVIDERS[parsedUrl.hostname.toLowerCase()];
  if (!provider) return null;
  const parts = parsedUrl.pathname.split('/').filter(Boolean);
  if (parts.length < 2 || !['c', 'chat'].includes(parts[0].toLowerCase())) return null;
  const digest = await crypto.subtle.digest(
    'SHA-256', new TextEncoder().encode(`${provider}:${parts[1]}`));
  return Array.from(new Uint8Array(digest))
    .map((byte) => byte.toString(16).padStart(2, '0')).join('').slice(0, 20);
}

async function pairingToken() {
  const result = await chrome.storage.local.get(['pairingToken', 'privacyConsent', 'privacyConsentVersion']);
  return result.privacyConsent === true && result.privacyConsentVersion >= PATH_CONSENT_VERSION
    ? (result.pairingToken || '') : '';
}

async function hasPrivacyConsent() {
  const result = await chrome.storage.local.get(['privacyConsent', 'privacyConsentVersion']);
  return result.privacyConsent === true && result.privacyConsentVersion >= PATH_CONSENT_VERSION;
}

async function updateBadge(pending, connected) {
  await chrome.action.setBadgeBackgroundColor({
    color: connected ? '#3f7f62' : '#b47b20'
  });
  await chrome.action.setBadgeText({
    text: pending > 0 ? String(Math.min(pending, 99)) : (connected ? '✓' : '!')
  });
  await chrome.action.setTitle({
    title: pending > 0
      ? `GestHora: ${pending} evento(s) aguardando envio`
      : (connected ? 'GestHora conectado' : 'GestHora sem conexão')
  });
}

async function sendPayload(payload, token) {
  const response = await fetch(ENDPOINT, {
    method: 'POST',
    signal: AbortSignal.timeout(7000),
    headers: {
      'Content-Type': 'application/json',
      'X-Hour-Counter-Token': token
    },
    body: JSON.stringify(payload)
  });
  if (response.ok) {
    await chrome.storage.local.set({ lastSyncAt: new Date().toISOString() });
  }
  return response.ok;
}

async function enqueue(payload) {
  const stored = await chrome.storage.local.get(QUEUE_KEY);
  const pending = Array.isArray(stored[QUEUE_KEY]) ? stored[QUEUE_KEY] : [];
  if (!pending.some((item) => item.event_id === payload.event_id)) {
    pending.push(payload);
  }
  const trimmed = pending.slice(-MAX_PENDING);
  await chrome.storage.local.set({ [QUEUE_KEY]: trimmed });
  await updateBadge(trimmed.length, false);
}

async function flushPendingNow() {
  const token = await pairingToken();
  const stored = await chrome.storage.local.get(QUEUE_KEY);
  const pending = Array.isArray(stored[QUEUE_KEY]) ? stored[QUEUE_KEY] : [];
  if (!token) {
    await updateBadge(pending.length, false);
    return { ok: false, pending: pending.length };
  }
  let sent = 0;
  try {
    while (pending.length && sent < MAX_FLUSH_PER_RUN) {
      if (!await sendPayload(pending[0], token)) break;
      pending.shift();
      sent += 1;
    }
  } catch {
    // O agente local pode estar reiniciando. A fila permanece no navegador.
  }
  await chrome.storage.local.set({ [QUEUE_KEY]: pending });
  await updateBadge(pending.length, pending.length === 0);
  return { ok: pending.length === 0, pending: pending.length };
}

function flushPending() {
  if (!flushPromise) {
    flushPromise = flushPendingNow().finally(() => { flushPromise = null; });
  }
  return flushPromise;
}

// Origem e caminho; parâmetros e fragmentos são descartados. Única exceção: o
// número do chat do Komunic, que vira parte do caminho.
function capturedUrl(parsed) {
  if (parsed.hostname === 'meet.google.com') return `${parsed.protocol}//${parsed.host}/`;
  const chat = parsed.origin === 'https://app.komunic.net' && /^\/newchat\/?$/.test(parsed.pathname)
    ? parsed.searchParams.get('chat') : null;
  if (chat && /^\d{1,12}$/.test(chat)) return `${parsed.origin}/newchat/chat/${chat}`;
  return `${parsed.protocol}//${parsed.host}${parsed.pathname || '/'}`;
}

async function publish(tab, event = 'active') {
  if (!await hasPrivacyConsent()) return false;
  if (!tab?.active || !tab.url) return false;
  let parsed;
  try { parsed = new URL(tab.url); } catch { return false; }
  if (!['http:', 'https:'].includes(parsed.protocol)) return false;
  const browserWindow = await chrome.windows.get(tab.windowId).catch(() => null);
  const media = mediaForTab(tab.id);
  const convId = await conversationId(parsed);
  await enqueue({
    event_id: crypto.randomUUID(),
    captured_at: new Date().toISOString(),
    browser: browserName(),
    host: parsed.hostname,
    source_url: capturedUrl(parsed).slice(0, 2048),
    title: tab.title || '',
    event,
    tab_id: tab.id,
    window_id: tab.windowId,
    media_kind: browserWindow?.state === 'minimized' ? '' : (media?.kind || ''),
    media_session: browserWindow?.state === 'minimized' ? '' : (media?.sessionId || ''),
    window_focused: Boolean(browserWindow?.focused),
    window_visible: Boolean(browserWindow && browserWindow.state !== 'minimized'),
    ...(convId ? { conv_id: convId } : {})
  });
  const result = await flushPending();
  return result.ok;
}

// Maps the agent's structured 403 'reason' (from hour_counter_agent's
// BrowserAuthorization) to a ConnectionState + user-facing message, so
// 'expired_token' and 'account_mismatch' are no longer reported as the
// same generic failure.
const PAIR_REASON_STATES = {
  expired_token: {state: 'sessionExpired', error: 'A sessão expirou. Entre novamente para renovar o acesso.'},
  account_mismatch: {state: 'incompatibleAccount', error: 'A conta do agente é diferente da conta da extensão. Saia e entre com a conta correta.'},
  invalid_token: {state: 'sessionExpired', error: 'Sessão inválida. Entre novamente.'},
  missing_token: {state: 'sessionExpired', error: 'Sessão não encontrada. Entre novamente.'},
  network_error: {state: 'technicalError', error: 'O agente encontrou um erro técnico ao verificar a conta.'},
};

async function pairWithAccount(accessToken, privacyConsent) {
  if (!privacyConsent) return {ok: false, state: 'needsConsent', error: 'Autorize a coleta do navegador para conectar.'};
  if (typeof accessToken !== 'string' || !accessToken.trim()) return {ok: false, state: 'sessionExpired', error: 'Entre na sua conta antes de conectar.'};
  const consent = await chrome.storage.local.get(['privacyConsent', 'privacyConsentVersion']);
  if (consent.privacyConsent !== true || consent.privacyConsentVersion < PATH_CONSENT_VERSION) {
    await chrome.storage.local.set({privacyConsent: true, privacyConsentVersion: PATH_CONSENT_VERSION, privacyConsentAt: new Date().toISOString()});
  }
  try {
    const response = await fetch(PAIR_ENDPOINT, {
      method: 'POST',
      signal: AbortSignal.timeout(10000),
      headers: {'Authorization': 'Bearer ' + accessToken, 'Content-Type': 'application/json'},
      body: '{}'
    });
    if (!response.ok) {
      let reason;
      try { reason = (await response.json())?.reason; } catch { /* body may be empty */ }
      const mapped = reason && PAIR_REASON_STATES[reason];
      if (mapped) return {ok: false, privacyConsent: true, state: mapped.state, error: mapped.error};
      return {ok: false, privacyConsent: true, state: response.status === 403 ? 'incompatibleAccount' : 'technicalError', error: response.status === 403 ? 'A conta do agente é diferente da conta da extensão.' : 'O agente não autorizou a conexão.'};
    }
    const data = await response.json();
    if (typeof data.pairing_token !== 'string' || !data.pairing_token) return {ok: false, privacyConsent: true, state: 'technicalError', error: 'O agente não retornou uma conexão válida.'};
    await chrome.storage.local.set({pairingToken: data.pairing_token, privacyConsent: true, privacyConsentVersion: PATH_CONSENT_VERSION, privacyConsentAt: new Date().toISOString()});
    return await verifyConnection();
  } catch {
    return {ok: false, privacyConsent: true, state: 'agentUnavailable', error: 'O agente local não respondeu. Instale ou abra o GestHora para Windows.'};
  }
}

async function refreshAgentAuthorization(force = false) {
  if (authorizationPromise) return authorizationPromise;
  if (!force && Date.now() - lastAuthorizationAt < (lastAuthorizationSucceeded ? 240000 : 30000)) return;
  authorizationPromise = (async () => {
    lastAuthorizationAt = Date.now();
    if (!await hasPrivacyConsent()) return;
    const stored = await chrome.storage.local.get(AUTH_STORAGE_KEY);
    let session;
    try { session = JSON.parse(stored[AUTH_STORAGE_KEY] || 'null'); } catch { return; }
    if (!session?.access_token) return;
    const expiresAt = Number(session.expires_at || 0);
    if (expiresAt <= Math.floor(Date.now() / 1000) + 300) {
      if (!session.refresh_token) return;
      try {
        const response = await fetch(SUPABASE_URL + '/auth/v1/token?grant_type=refresh_token', {
          method: 'POST',
          signal: AbortSignal.timeout(10000),
          headers: {'Content-Type': 'application/json', 'apikey': SUPABASE_KEY},
          body: JSON.stringify({refresh_token: session.refresh_token})
        });
        if (!response.ok) return;
        const refreshed = await response.json();
        if (!refreshed.access_token || !refreshed.refresh_token) return;
        session = {...session, ...refreshed,
          expires_at: Math.floor(Date.now() / 1000) + Number(refreshed.expires_in || 3600)};
        await chrome.storage.local.set({[AUTH_STORAGE_KEY]: JSON.stringify(session)});
      } catch { return; }
    }
    if (Number(session.expires_at || 0) > Math.floor(Date.now() / 1000) + 30) {
      const result = await pairWithAccount(session.access_token, true);
      lastAuthorizationSucceeded = Boolean(result.ok);
      return result;
    }
  })().finally(() => { authorizationPromise = null; });
  return authorizationPromise;
}

async function verifyConnection() {
  const consent = await hasPrivacyConsent();
  const token = await pairingToken();
  const stored = await chrome.storage.local.get([QUEUE_KEY, 'lastSyncAt', 'pairingToken']);
  const snapshot = { privacyConsent: consent, paired: typeof stored.pairingToken === 'string' && Boolean(stored.pairingToken.trim()), pending: Array.isArray(stored[QUEUE_KEY]) ? stored[QUEUE_KEY].length : 0, lastSyncAt: stored.lastSyncAt || '' };
  // needsConsent / pairing are reported before any network call: a missing
  // consent or pairing token is never proof the agent itself is absent.
  if (!consent) return { ...snapshot, ok: false, state: 'needsConsent', error: 'Autorize a coleta para conectar o agente automaticamente.' };
  if (!token) return { ...snapshot, ok: false, state: 'pairing', error: 'Agente ainda não pareado. A conexão será concluída automaticamente após o login.' };
  try {
    const response = await fetch(PING_ENDPOINT, {
      method: 'POST', headers: { 'X-Hour-Counter-Token': token }, signal: AbortSignal.timeout(7000)
    });
    if (!response.ok) {
      const expired = response.status === 401 || response.status === 403;
      return { ...snapshot, ok: false, state: expired ? 'sessionExpired' : 'technicalError', error: expired ? 'A conexão local expirou. O GestHora tentará reconectar automaticamente.' : 'O agente não conseguiu verificar a conexão.' };
    }
    const agent = await response.json();
    const result = await flushPending();
    const latest = await chrome.storage.local.get('lastSyncAt');
    return { ...snapshot, ...result, ok: true, state: agent.state || 'connected', device: agent.device || '', syncState: agent.sync_state || 'unknown', serverTime: agent.server_time || '', agentStartedAt: agent.started_at || '', lastSyncAt: latest.lastSyncAt || '' };
  } catch {
    return { ...snapshot, ok: false, state: 'agentUnavailable', error: 'O agente local não respondeu. Verifique se ele está em execução.' };
  }
}

async function ensureConnection(force = false) {
  const current = await verifyConnection();
  if (current.ok || !current.privacyConsent) return current;
  await refreshAgentAuthorization(force);
  return verifyConnection();
}
async function fetchCollectionGaps(day) {
  const token = await pairingToken();
  if (!token || !/^\d{4}-\d{2}-\d{2}$/.test(day)) {
    return {collection_state: 'unavailable', gaps: []};
  }
  try {
    const response = await fetch(GAPS_ENDPOINT, {
      method: 'POST',
      signal: AbortSignal.timeout(10000),
      headers: {'Content-Type': 'application/json', 'X-Hour-Counter-Token': token},
      body: JSON.stringify({day})
    });
    if (!response.ok) throw new Error('agent unavailable');
    return await response.json();
  } catch {
    return {collection_state: 'unavailable', gaps: []};
  }
}

async function passiveOverlaps(day, selection) {
  const token = await pairingToken();
  if (!token || !/^\d{4}-\d{2}-\d{2}$/.test(day)) return {ok:false, periods:[]};
  try {
    const response = await fetch(PASSIVE_ENDPOINT + (selection ? '/choose' : ''), {
      method:'POST', signal:AbortSignal.timeout(10000),
      headers:{'Content-Type':'application/json','X-Hour-Counter-Token':token},
      body:JSON.stringify({day,...selection})
    });
    return response.ok ? await response.json() : {ok:false, periods:[]};
  } catch { return {ok:false, periods:[]}; }
}


// ---- Foco por projeto -------------------------------------------------
// O agente decide o instante efetivo de entrada e saida. Aqui so traduzimos
// eventos do navegador e mantemos a sessao viva enquanto a pagina existir.
async function callScope(action, body) {
  const token = await pairingToken();
  if (!token) return {ok: false, state: 'unavailable'};
  try {
    const response = await fetch(SCOPE_BASE + action, {
      method: 'POST',
      signal: AbortSignal.timeout(8000),
      headers: {'Content-Type': 'application/json', 'X-Hour-Counter-Token': token},
      body: JSON.stringify(body || {})
    });
    if (!response.ok) {
      return {ok: false, state: response.status === 503 ? 'unavailable' : 'error'};
    }
    return await response.json();
  } catch {
    return {ok: false, state: 'unavailable'};
  }
}

async function storedScope() {
  const result = await chrome.storage.local.get(SCOPE_KEY);
  return result[SCOPE_KEY] || null;
}

async function activateScope(projectId, documentId, tabId, clientId) {
  const state = await callScope('activate', {
    project_id: projectId, document_id: documentId, client_id: clientId ?? null
  });
  if (state?.state === 'active' && state.session_id) {
    await chrome.storage.local.set({[SCOPE_KEY]: {
      sessionId: state.session_id, projectId, documentId, tabId: tabId ?? null, clientId: clientId ?? null
    }});
  }
  return state;
}

async function deactivateScope(sessionId) {
  if (!sessionId) return {ok: true, state: 'inactive'};
  const state = await callScope('deactivate', {session_id: sessionId});
  const stored = await storedScope();
  // So limpa o registro local se a sessao encerrada for a guardada: uma saida
  // atrasada da aba antiga nao pode apagar a sessao que outra aba abriu.
  if (stored && stored.sessionId === sessionId) {
    await chrome.storage.local.remove(SCOPE_KEY);
  }
  return state;
}

async function renewScope() {
  const stored = await storedScope();
  if (!stored?.sessionId) return;
  // Quem confirma que a pagina existe e o background: timer dentro da aba e
  // limitado quando ela esta oculta, e nao prova nada apos um crash.
  if (stored.tabId !== null && stored.tabId !== undefined) {
    let viva = false;
    try {
      const tab = await chrome.tabs.get(stored.tabId);
      viva = Boolean(tab && tab.id === stored.tabId);
    } catch {
      viva = false;
    }
    if (!viva) {
      await deactivateScope(stored.sessionId);
      return;
    }
  }
  await callScope('renew', {session_id: stored.sessionId});
}

chrome.tabs.onRemoved.addListener(async (tabId) => {
  for (const [key, state] of mediaFrames) if (state.tabId === tabId) mediaFrames.delete(key);
  const stored = await storedScope();
  if (stored && stored.tabId === tabId) await deactivateScope(stored.sessionId);
});


// Ponte do site: mesmas operacoes de escopo, nunca token nem proxy generico.
chrome.runtime.onMessageExternal.addListener((message, sender, sendResponse) => {
  if (!SITE_ORIGINS.includes(sender?.origin || '')) {
    sendResponse({ok: false, state: 'error', error: 'Origem não autorizada.'});
    return false;
  }
  if (message?.type === 'project-scope-activate') {
    activateScope(message.projectId, message.documentId, sender?.tab?.id, message.clientId)
      .then(sendResponse)
      .catch(error => sendResponse({ok: false, state: 'error', details: error?.message}));
    return true;
  }
  if (message?.type === 'project-scope-deactivate') {
    deactivateScope(message.sessionId)
      .then(sendResponse)
      .catch(error => sendResponse({ok: false, state: 'error', details: error?.message}));
    return true;
  }
  if (message?.type === 'project-scope-status') {
    callScope('status', {})
      .then(sendResponse)
      .catch(error => sendResponse({ok: false, state: 'error', details: error?.message}));
    return true;
  }
  sendResponse({ok: false, state: 'error', error: 'Operação não suportada.'});
  return false;
});

async function publishFocused(event = 'heartbeat') {
  const tabs = await chrome.tabs.query({ active: true, lastFocusedWindow: true });
  const visible = tabs.find((tab) => /^https?:/i.test(tab.url || ''));
  return publish(visible, event);
}

function scheduleHeartbeat() {
  chrome.alarms.create(HEARTBEAT_ALARM, { periodInMinutes: 0.5 });
}

// A aba pode fechar antes do get resolver ("No tab with id"): nada a publicar.
chrome.tabs.onActivated.addListener(({ tabId }) => {
  chrome.tabs.get(tabId).then((tab) => publish(tab)).catch(() => {});
});
chrome.tabs.onUpdated.addListener((_tabId, changeInfo, tab) => {
  if (changeInfo.url) {
    for (const [key, state] of mediaFrames) if (state.tabId === _tabId) mediaFrames.delete(key);
  }
  if (tab.active && (changeInfo.status === 'complete' || changeInfo.title || changeInfo.url)) {
    publish(tab, 'updated');
  }
});
chrome.windows.onFocusChanged.addListener(async (windowId) => {
  if (windowId === chrome.windows.WINDOW_ID_NONE) return;
  const [tab] = await chrome.tabs.query({ active: true, windowId });
  publish(tab, 'focus');
});
chrome.alarms.onAlarm.addListener((alarm) => {
  if (alarm.name === HEARTBEAT_ALARM) {
    refreshAgentAuthorization().then(() => flushPending()).then(() => publishFocused()).then(() => renewScope());
  }
});
chrome.runtime.onMessage.addListener((message, _sender, sendResponse) => {
  if (message?.type === 'passive-media') {
    const tab = _sender.tab;
    if (tab?.active && tab.url) {
      const key = `${tab.id}:${_sender.frameId ?? 0}`;
      if (['meeting','video'].includes(message.kind) &&
          /^[0-9a-f-]{36}$/i.test(message.sessionId || '')) {
        mediaFrames.set(key, {tabId:tab.id,kind:message.kind,
          sessionId:message.sessionId,seenAt:Date.now()});
      } else {
        mediaFrames.delete(key);
      }
      publish(tab, 'media').catch(() => {});
    }
    sendResponse({ok:true});
    return false;
  }
  // Every branch must call sendResponse, including on rejection: an
  // uncaught rejection here leaves the frontend's message port waiting
  // indefinitely instead of surfacing a structured error.
  if (message?.type === 'verify-connection') {
    ensureConnection(Boolean(message.force))
      .then(sendResponse)
      .catch(error => sendResponse({ok: false, state: 'technicalError', pending: 0, error: 'Erro inesperado ao verificar a conexão.', details: error?.message}));
    return true;
  }
  if (message?.type === 'pair-with-account') {
    pairWithAccount(message.accessToken, message.privacyConsent)
      .then(sendResponse)
      .catch(error => sendResponse({ok: false, state: 'technicalError', error: 'Erro inesperado ao parear a conta.', details: error?.message}));
    return true;
  }
  if (message?.type === 'project-scope-activate') {
    activateScope(message.projectId, message.documentId, _sender?.tab?.id, message.clientId)
      .then(sendResponse)
      .catch(error => sendResponse({ok: false, state: 'error', details: error?.message}));
    return true;
  }
  if (message?.type === 'project-scope-deactivate') {
    deactivateScope(message.sessionId)
      .then(sendResponse)
      .catch(error => sendResponse({ok: false, state: 'error', details: error?.message}));
    return true;
  }
  if (message?.type === 'project-scope-status') {
    callScope('status', {})
      .then(sendResponse)
      .catch(error => sendResponse({ok: false, state: 'error', details: error?.message}));
    return true;
  }
  if (message?.type === 'collection-gaps') {
    fetchCollectionGaps(message.day)
      .then(sendResponse)
      .catch(() => sendResponse({collection_state: 'unavailable', gaps: []}));
    return true;
  }
  if (message?.type === 'passive-overlaps') {
    passiveOverlaps(message.day).then(sendResponse).catch(() => sendResponse({ok:false,periods:[]}));
    return true;
  }
  if (message?.type === 'choose-passive-overlap') {
    passiveOverlaps(message.day, {id:message.id,choice:message.choice})
      .then(sendResponse).catch(() => sendResponse({ok:false}));
    return true;
  }
  return false;
});
chrome.runtime.onInstalled.addListener(() => {
  scheduleHeartbeat();
  refreshAgentAuthorization(true).then(() => flushPending());
});
chrome.runtime.onStartup.addListener(() => {
  scheduleHeartbeat();
  refreshAgentAuthorization(true).then(() => flushPending()).then(() => publishFocused('startup'));
});
scheduleHeartbeat();
refreshAgentAuthorization(true).then(() => flushPending());
chrome.action.onClicked.addListener(() => chrome.runtime.openOptionsPage());
