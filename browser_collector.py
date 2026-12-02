"""Local browser-event receiver used only for collector comparison."""

import datetime as dt
import hmac
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import secrets
import sqlite3
import threading
import uuid
from urllib.parse import urlsplit

HOST = '127.0.0.1'
PORT = 5601
MAX_BODY_BYTES = 16_384
HEARTBEAT_SECONDS = 30.0
MAX_INTERVAL_SECONDS = 45.0
RETENTION_DAYS = 30
BROWSER_APPS = {'edge', 'chrome'}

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
    def __init__(self, path, protect):
        self.path = Path(path)
        self.protect = protect
        self.lock = threading.Lock()
        db = self._connect()
        try:
            db.execute('pragma journal_mode=wal')
            db.execute("""create table if not exists browser_events (
                id integer primary key autoincrement,
                captured_at text not null, day text not null,
                browser text not null, host text not null,
                title blob not null, event text not null)""")
            columns = {
                row[1] for row in db.execute(
                    'pragma table_info(browser_events)').fetchall()
            }
            if 'event_id' not in columns:
                db.execute('alter table browser_events add column event_id text')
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
               event_id=None, captured_at=None):
        browser = str(browser or '').strip().lower()
        host = normalize_host(host)
        if browser not in BROWSER_APPS or not host:
            raise ValueError('browser ou host invalido')
        clean_title = ' '.join(str(title or '').split())[:300]
        encrypted = self.protect(clean_title.encode('utf-8')) if clean_title else b''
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
        with self.lock:
            db = self._connect()
            try:
                db.execute("""insert or ignore into browser_events(
                    captured_at,day,browser,host,title,event,event_id)
                    values(?,?,?,?,?,?,?)""",
                    (captured.isoformat(), captured.date().isoformat(),
                     browser, host, encrypted, str(event or 'active')[:32],
                     clean_event_id))
                db.commit()
            finally:
                db.close()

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
                where day=? and state='active' and active_seconds>0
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


def make_handler(store, expected_token):
    class Handler(BaseHTTPRequestHandler):
        server_version = 'HourCounterLocal/1'
        def _reply(self, status, payload):
            body = json.dumps(payload, separators=(',', ':')).encode('utf-8')
            self.send_response(status)
            self.send_header('Content-Type', 'application/json')
            self.send_header('Content-Length',
                             '0' if status == 204 else str(len(body)))
            self.send_header('Access-Control-Allow-Origin', '*')
            self.send_header('Access-Control-Allow-Headers',
                             'Content-Type, X-Hour-Counter-Token')
            self.send_header('Access-Control-Allow-Methods', 'POST, OPTIONS')
            self.send_header('Access-Control-Allow-Private-Network', 'true')
            self.send_header('Cache-Control', 'no-store')
            self.end_headers()
            if status != 204:
                self.wfile.write(body)
        def do_OPTIONS(self):
            self._reply(204, {})
        def do_POST(self):
            supplied = self.headers.get('X-Hour-Counter-Token', '')
            if self.path not in ('/v1/browser-event', '/v1/ping'):
                self._reply(404, {'ok': False})
                return
            if not hmac.compare_digest(str(supplied or ''), expected_token):
                self._reply(401, {'ok': False})
                return
            if self.path == '/v1/ping':
                self._reply(200, {'ok': True})
                return
            try:
                size = int(self.headers.get('Content-Length', '0'))
                if size <= 0 or size > MAX_BODY_BYTES:
                    raise ValueError('tamanho invalido')
                payload = json.loads(self.rfile.read(size).decode('utf-8'))
                store.record(
                    payload.get('browser'), payload.get('host'),
                    payload.get('title'), payload.get('event'),
                    payload.get('event_id'), payload.get('captured_at'))
                self._reply(202, {'ok': True})
            except (ValueError, UnicodeDecodeError, json.JSONDecodeError):
                self._reply(400, {'ok': False})
        def log_message(self, _format, *_args):
            return
    return Handler

def start_server(store, token, host=HOST, port=PORT):
    server = ThreadingHTTPServer((host, port), make_handler(store, token))
    thread = threading.Thread(target=server.serve_forever,
                              name='hour-counter-browser', daemon=True)
    thread.start()
    return server
