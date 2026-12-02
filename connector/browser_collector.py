"""Local browser-event receiver used only for collector comparison."""

import datetime as dt
import hmac
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import re
import secrets
import socket
import sqlite3
import threading
import uuid
from urllib.parse import urlsplit, urlunsplit

CONV_ID_PATTERN = re.compile(r'[0-9a-f]{8,64}')

HOST = '127.0.0.1'
PORT = 5601
MAX_BODY_BYTES = 16_384
HEARTBEAT_SECONDS = 30.0
MAX_INTERVAL_SECONDS = 45.0
RETENTION_DAYS = 30
BROWSER_APPS = {'edge', 'chrome'}

def normalize_page_url(value):
    """Keep HTTP(S) origin + path; discard credentials, query and fragment."""
    raw = str(value or '').strip()
    if not raw or len(raw) > 4096:
        return ''
    try:
        parsed = urlsplit(raw)
        scheme = parsed.scheme.lower()
        if scheme not in {'http', 'https'} or not parsed.hostname:
            return ''
        host = parsed.hostname.encode('idna').decode('ascii').lower().rstrip('.')
        if ':' in host and not host.startswith('['):
            host = f'[{host}]'
        port = parsed.port
        if port and not ((scheme == 'http' and port == 80) or (scheme == 'https' and port == 443)):
            host += f':{port}'
        path = parsed.path or '/'
        result = urlunsplit((scheme, host, path, '', ''))
        return result if len(result) <= 2048 else ''
    except (UnicodeError, ValueError):
        return ''


def normalize_host(value):
    """Return a hostname only, discarding paths, queries, fragments and credentials."""
    raw = str(value or '').strip()
    if not raw:
        return ''
    candidate = raw if '://' in raw else f'https://{raw}'
    try:
        host = (urlsplit(candidate).hostname or '').lower().rstrip('.')
    except ValueError:
        return ''
    if host.startswith('www.'):
        host = host[4:]
    return host[:253]

class BrowserStore:
    def __init__(self, path, protect, unprotect=None):
        self.path = Path(path)
        self.protect = protect
        self.unprotect = unprotect
        self.lock = threading.Lock()
        db = self._connect()
        try:
            db.execute('pragma journal_mode=wal')
            db.execute("""create table if not exists browser_events (
                id integer primary key autoincrement,
                captured_at text not null, day text not null,
                browser text not null, host text not null,
                title blob not null, event text not null, source_url blob)""")
            columns = {
                row[1] for row in db.execute(
                    'pragma table_info(browser_events)').fetchall()
            }
            if 'source_url' not in columns:
                db.execute('alter table browser_events add column source_url blob')
            if 'event_id' not in columns:
                db.execute('alter table browser_events add column event_id text')
            if 'conv_id' not in columns:
                db.execute('alter table browser_events add column conv_id text')
            for column, definition in (
                ('tab_id', 'integer'), ('window_id', 'integer'),
                ('media_kind', "text not null default ''"),
                ('media_session', "text not null default ''"),
                ('window_focused', 'integer not null default 0'),
                ('window_visible', 'integer not null default 0')):
                if column not in columns:
                    db.execute(f'alter table browser_events add column {column} {definition}')
            db.execute("""create index if not exists browser_events_day_idx
                          on browser_events(day,captured_at)""")
            db.execute("""create unique index if not exists browser_events_event_id_idx
                          on browser_events(event_id)
                          where event_id is not null""")
            cutoff = (dt.datetime.now().astimezone()
                      - dt.timedelta(days=RETENTION_DAYS)).isoformat()
            db.execute('delete from browser_events where captured_at<?',
                       (cutoff,))
            db.commit()
        finally:
            db.close()

    def _connect(self):
        return sqlite3.connect(self.path, timeout=15)

    def record(self, browser, host, title, event='active',
               event_id=None, captured_at=None, conv_id=None, source_url=None,
               tab_id=None, window_id=None, media_kind='', media_session='',
               window_focused=False, window_visible=False):
        browser = str(browser or '').strip().lower()
        host = normalize_host(host)
        if browser not in BROWSER_APPS or not host:
            raise ValueError('browser ou host invalido')
        clean_conv_id = str(conv_id or '').strip().lower()
        if clean_conv_id and not CONV_ID_PATTERN.fullmatch(clean_conv_id):
            raise ValueError('conv_id invalido')
        clean_title = ' '.join(str(title or '').split())[:300]
        encrypted = self.protect(clean_title.encode('utf-8')) if clean_title else b''
        clean_url = normalize_page_url(source_url)
        encrypted_url = self.protect(clean_url.encode('utf-8')) if clean_url else None
        now = dt.datetime.now().astimezone()
        captured = now
        if captured_at:
            captured = dt.datetime.fromisoformat(
                str(captured_at).replace('Z', '+00:00'))
            if captured.tzinfo is None:
                raise ValueError('captured_at sem fuso horario')
            captured = captured.astimezone()
            if captured > now + dt.timedelta(minutes=5):
                raise ValueError('captured_at no futuro')
            if captured < now - dt.timedelta(days=RETENTION_DAYS):
                raise ValueError('captured_at expirado')
        clean_event_id = None
        if event_id:
            clean_event_id = str(uuid.UUID(str(event_id)))
        if media_kind not in ('', 'meeting', 'video'):
            raise ValueError('tipo de mídia inválido')
        if media_kind:
            media_session = str(uuid.UUID(str(media_session)))
        else:
            media_session = ''
        if tab_id is not None and (type(tab_id) is not int or tab_id < 0):
            raise ValueError('aba inválida')
        if window_id is not None and (type(window_id) is not int or window_id < 0):
            raise ValueError('janela inválida')
        if type(window_focused) is not bool or type(window_visible) is not bool:
            raise ValueError('foco inválido')
        with self.lock:
            db = self._connect()
            try:
                db.execute("""insert or ignore into browser_events(
                    captured_at,day,browser,host,title,event,event_id,conv_id,source_url,
                    tab_id,window_id,media_kind,media_session,window_focused,window_visible)
                    values(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)""",
                    (captured.isoformat(), captured.date().isoformat(),
                     browser, host, encrypted, str(event or 'active')[:32],
                     clean_event_id, clean_conv_id or None, encrypted_url,
                     tab_id, window_id, media_kind, media_session,
                     int(window_focused), int(window_visible)))
                db.commit()
            finally:
                db.close()

    def current_media(self, now=None):
        """Recent media in each browser window; newer tab/stop events supersede it."""
        now = now or dt.datetime.now().astimezone()
        db = self._connect()
        try:
            rows = db.execute("""select id,captured_at,browser,host,title,source_url,
                    window_id,media_kind,media_session,window_focused,window_visible
                from browser_events where window_id is not null
                order by id desc limit 1000""").fetchall()
        finally:
            db.close()
        seen = set()
        sessions = []
        for row in rows:
            (event_id, stamp, browser, host, title, source_url, window_id,
             kind, session_id, focused, visible) = row
            key = (browser, window_id)
            if key in seen:
                continue
            seen.add(key)
            try:
                age = (now - dt.datetime.fromisoformat(stamp)).total_seconds()
            except ValueError:
                continue
            if age < 0 or age > 25 or not kind or not visible:
                continue
            def decode(value):
                if not value or not self.unprotect:
                    return ''
                try:
                    return self.unprotect(value).decode('utf-8')
                except (OSError, ValueError, UnicodeError):
                    return ''
            sessions.append({'event_id':event_id,'browser':browser,'host':host,
                'title':decode(title),'source_url':decode(source_url),
                'kind':kind,'session_id':session_id,'focused':bool(focused)})
        return sessions

    def summary(self, day, now=None):
        day_text = day.isoformat() if hasattr(day, 'isoformat') else str(day)
        now = now or dt.datetime.now().astimezone()
        db = self._connect()
        try:
            browser_rows = db.execute("""
                select captured_at,browser,host
                from browser_events where day=? order by captured_at,id
            """, (day_text,)).fetchall()
            native_rows = db.execute("""
                select started_at,ended_at,app
                from native_events
                where day=? and state in ('active','passive') and active_seconds>0
                  and lower(app) in ('msedge','msedge.exe','edge','edge.exe',
                                     'chrome','chrome.exe','google-chrome',
                                     'google-chrome.exe')
                order by started_at
            """, (day_text,)).fetchall()
        finally:
            db.close()
        active = []
        for started_at, ended_at, app in native_rows:
            try:
                start = dt.datetime.fromisoformat(started_at)
                end = dt.datetime.fromisoformat(ended_at)
            except (TypeError, ValueError):
                continue
            name = str(app).lower().removesuffix('.exe')
            name = 'edge' if name == 'msedge' else (
                'chrome' if name == 'google-chrome' else name)
            if end > start:
                active.append((start, end, name))
        sites = {}
        observed = 0.0
        for index, (captured_at, browser_name, host) in enumerate(browser_rows):
            try:
                start = dt.datetime.fromisoformat(captured_at)
            except (TypeError, ValueError):
                continue
            if index + 1 < len(browser_rows):
                try:
                    candidate = dt.datetime.fromisoformat(browser_rows[index + 1][0])
                except (TypeError, ValueError):
                    candidate = start + dt.timedelta(seconds=HEARTBEAT_SECONDS)
            else:
                candidate = min(now, start + dt.timedelta(seconds=HEARTBEAT_SECONDS))
            end = min(candidate, start + dt.timedelta(seconds=MAX_INTERVAL_SECONDS))
            if end <= start:
                continue
            seconds = 0.0
            for active_start, active_end, active_browser in active:
                if active_browser != browser_name:
                    continue
                overlap = (min(end, active_end) - max(start, active_start)).total_seconds()
                if overlap > 0:
                    seconds += overlap
            seconds = min(seconds, (end - start).total_seconds())
            if seconds <= 0:
                continue
            key = normalize_host(host)
            sites[key] = sites.get(key, 0.0) + seconds
            observed += seconds
        return {
            'seconds': observed, 'sites': sites, 'events': len(browser_rows),
            'started_at': browser_rows[0][0] if browser_rows else None,
            'ended_at': (min(now, dt.datetime.fromisoformat(browser_rows[-1][0])
                             + dt.timedelta(seconds=HEARTBEAT_SECONDS)).isoformat()
                         if browser_rows else None),
        }


def load_or_create_token(path, protect, unprotect):
    path = Path(path)
    if path.exists():
        return unprotect(path.read_bytes()).decode('utf-8')
    path.parent.mkdir(parents=True, exist_ok=True)
    token = secrets.token_urlsafe(32)
    temporary = path.with_suffix(path.suffix + '.tmp')
    temporary.write_bytes(protect(token.encode('utf-8')))
    temporary.replace(path)
    return token

def is_authorized(path, supplied, expected_token):
    return (path == '/v1/browser-event'
            and hmac.compare_digest(str(supplied or ''), expected_token))


BASE_PATHS = ('/v1/browser-event', '/v1/ping', '/v1/collection-gaps',
              '/v1/passive-overlaps', '/v1/passive-overlaps/choose')
SCOPE_PATHS = ('/v1/project-scope/activate', '/v1/project-scope/deactivate',
               '/v1/project-scope/renew', '/v1/project-scope/status')
MAX_SCOPE_BODY_BYTES = 512


def _scope_id(value):
    """Identificadores vêm do navegador: aceitar só texto curto e simples."""
    texto = str(value or '').strip()
    if not texto or len(texto) > 120:
        raise ValueError('identificador invalido')
    if not all(c.isalnum() or c in '-_:' for c in texto):
        raise ValueError('identificador invalido')
    return texto


def _scope_id_optional(value):
    """Como _scope_id, mas a ausência (cliente não aberto) é um estado válido."""
    if value is None or value == '':
        return None
    return _scope_id(value)


def make_handler(store, expected_token, account_matches=None, status_provider=None, gap_provider=None,
                 scope_provider=None, started_at=None, passive_provider=None):
    class Handler(BaseHTTPRequestHandler):
        server_version = 'HourCounterLocal/1'
        def _reply(self, status, payload):
            # Drenar aqui, e nao em cada rota, porque esquecer em uma delas
            # devolve o WinError 10053 de forma intermitente.
            self._drain()
            body = json.dumps(payload, separators=(',', ':')).encode('utf-8')
            self.send_response(status)
            self.send_header('Content-Type', 'application/json')
            self.send_header('Content-Length',
                             '0' if status == 204 else str(len(body)))
            self.send_header('Access-Control-Allow-Origin', '*')
            self.send_header('Access-Control-Allow-Headers',
                             'Content-Type, X-Hour-Counter-Token, Authorization')
            self.send_header('Access-Control-Allow-Methods', 'POST, OPTIONS')
            self.send_header('Access-Control-Allow-Private-Network', 'true')
            self.send_header('Cache-Control', 'no-store')
            self.end_headers()
            if status != 204:
                self.wfile.write(body)
        def _drain(self):
            """Consome o corpo antes de responder sem tê-lo lido.

            No Windows, fechar o socket com bytes ainda no buffer de recepção
            produz RST em vez de FIN, e o cliente recebe WinError 10053. As
            rotas que respondem sem olhar o corpo precisam descartá-lo.
            """
            if getattr(self, '_body_done', False):
                return
            self._body_done = True
            try:
                size = int(self.headers.get('Content-Length', '0'))
            except (TypeError, ValueError):
                return
            restante = min(max(size, 0), MAX_BODY_BYTES)
            while restante > 0:
                bloco = self.rfile.read(min(restante, 8192))
                if not bloco:
                    break
                restante -= len(bloco)
        def do_OPTIONS(self):
            self._reply(204, {})
        def do_POST(self):
            supplied = self.headers.get('X-Hour-Counter-Token', '')
            if self.path == '/v1/pair':
                authorization = self.headers.get('Authorization', '')
                access = authorization[7:] if authorization.startswith('Bearer ') else ''
                reason = None
                try:
                    if not access or not account_matches:
                        allowed = False
                    else:
                        result = account_matches(access)
                        # account_matches may return a plain bool (legacy
                        # callers) or a structured result object exposing
                        # .success and .reason (hour_counter_agent's
                        # BrowserAuthorization), which lets the extension
                        # distinguish expired tokens from account mismatches
                        # instead of a generic 403.
                        if hasattr(result, 'success'):
                            allowed = bool(result.success)
                            reason = getattr(result, 'reason', None)
                        else:
                            allowed = bool(result)
                except Exception:
                    allowed = False
                    reason = 'network_error'
                if not allowed:
                    payload = {'ok': False}
                    if reason:
                        payload['reason'] = reason
                    self._reply(403, payload)
                    return
                self._reply(200, {'ok': True, 'pairing_token': expected_token})
                return
            if self.path not in BASE_PATHS + SCOPE_PATHS:
                self._reply(404, {'ok': False})
                return
            if not hmac.compare_digest(str(supplied or ''), expected_token):
                self._reply(401, {'ok': False})
                return
            if self.path in SCOPE_PATHS:
                if not scope_provider:
                    self._reply(503, {'ok': False, 'state': 'unavailable'})
                    return
                try:
                    corpo = {}
                    size = int(self.headers.get('Content-Length', '0'))
                    if size > MAX_SCOPE_BODY_BYTES:
                        raise ValueError('corpo grande demais')
                    if size > 0:
                        self._body_done = True
                        corpo = json.loads(self.rfile.read(size).decode('utf-8'))
                    if not isinstance(corpo, dict):
                        raise ValueError('corpo invalido')
                except (ValueError, UnicodeDecodeError, json.JSONDecodeError):
                    self._reply(400, {'ok': False})
                    return
                try:
                    escopo = scope_provider()
                    if escopo is None:
                        self._reply(503, {'ok': False, 'state': 'unavailable'})
                        return
                    if self.path == '/v1/project-scope/status':
                        estado = escopo.status()
                    elif self.path == '/v1/project-scope/activate':
                        estado = escopo.activate(_scope_id(corpo.get('project_id')),
                                                 _scope_id(corpo.get('document_id')),
                                                 _scope_id_optional(corpo.get('client_id')))
                    elif self.path == '/v1/project-scope/renew':
                        estado = escopo.renew(_scope_id(corpo.get('session_id')))
                    else:
                        estado = escopo.deactivate(_scope_id(corpo.get('session_id')))
                except ValueError:
                    self._reply(400, {'ok': False})
                    return
                except Exception:
                    self._reply(503, {'ok': False, 'state': 'error'})
                    return
                self._reply(200, dict(estado, ok=True))
                return
            if self.path == '/v1/collection-gaps':
                try:
                    size = int(self.headers.get('Content-Length', '0'))
                    if size <= 0 or size > 256:
                        raise ValueError('tamanho invalido')
                    self._body_done = True
                    payload = json.loads(self.rfile.read(size).decode('utf-8'))
                    day = dt.date.fromisoformat(payload['day']).isoformat()
                except (ValueError, KeyError, TypeError, UnicodeDecodeError):
                    self._reply(400, {'ok': False})
                    return
                if not gap_provider:
                    self._reply(503, {'ok': False})
                    return
                try:
                    self._reply(200, gap_provider(day))
                except Exception:
                    self._reply(503, {'ok': False})
                return
            if self.path in ('/v1/passive-overlaps', '/v1/passive-overlaps/choose'):
                try:
                    size = int(self.headers.get('Content-Length', '0'))
                    if size <= 0 or size > 512:
                        raise ValueError('tamanho invalido')
                    self._body_done = True
                    payload = json.loads(self.rfile.read(size).decode('utf-8'))
                    if not isinstance(payload, dict):
                        raise ValueError('corpo invalido')
                    day = dt.date.fromisoformat(payload['day']).isoformat()
                    if self.path.endswith('/choose'):
                        if type(payload.get('id')) is not int or payload.get('choice') not in ('foreground','media'):
                            raise ValueError('escolha invalida')
                except (ValueError, KeyError, TypeError, UnicodeDecodeError):
                    self._reply(400, {'ok': False})
                    return
                if not passive_provider:
                    self._reply(503, {'ok': False})
                    return
                try:
                    result = passive_provider('choose' if self.path.endswith('/choose') else 'list',
                                              dict(payload, day=day))
                    self._reply(200, dict(result, ok=True))
                except ValueError:
                    self._reply(400, {'ok': False})
                except Exception:
                    self._reply(503, {'ok': False})
                return
            if self.path == '/v1/ping':
                # Reaching here means the local token already validated
                # (checked above), so the agent is confirmed responsive.
                self._reply(200, {
                    'ok': True,
                    'state': 'connected',
                    'device': socket.gethostname(),
                    'server_time': dt.datetime.now().astimezone().isoformat(),
                    'sync_state': status_provider() if status_provider else 'unknown',
                    'started_at': started_at,
                })
                return
            try:
                size = int(self.headers.get('Content-Length', '0'))
                if size <= 0 or size > MAX_BODY_BYTES:
                    raise ValueError('tamanho invalido')
                self._body_done = True
                payload = json.loads(self.rfile.read(size).decode('utf-8'))
                store.record(
                    payload.get('browser'), payload.get('host'),
                    payload.get('title'), payload.get('event'),
                    payload.get('event_id'), payload.get('captured_at'),
                    payload.get('conv_id'), payload.get('source_url'),
                    payload.get('tab_id'), payload.get('window_id'),
                    payload.get('media_kind', ''), payload.get('media_session', ''),
                    payload.get('window_focused', False),
                    payload.get('window_visible', False))
                self._reply(202, {'ok': True})
            except (ValueError, UnicodeDecodeError, json.JSONDecodeError):
                self._reply(400, {'ok': False})
        def log_message(self, _format, *_args):
            return
    return Handler

def start_server(store, token, host=HOST, port=PORT, account_matches=None, status_provider=None, gap_provider=None,
                 scope_provider=None, handler_wrapper=None, passive_provider=None):
    started_at = dt.datetime.now().astimezone().isoformat()
    handler = make_handler(store, token, account_matches, status_provider,
                           gap_provider, scope_provider, started_at, passive_provider)
    server = ThreadingHTTPServer((host, port), handler_wrapper(handler) if handler_wrapper else handler)
    thread = threading.Thread(target=server.serve_forever,
                              name='hour-counter-browser', daemon=True)
    thread.start()
    return server
