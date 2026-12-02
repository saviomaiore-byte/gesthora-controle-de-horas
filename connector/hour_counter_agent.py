"""GestHora background agent for Windows.

Stores the Supabase session and collected window titles encrypted with Windows DPAPI.
Passwords and complete URLs are never stored. The native collector is the official
activity source; ActivityWatch is optional comparison evidence.
"""
import argparse
import base64
import binascii
import ctypes
from ctypes import wintypes
import datetime as dt
import filecmp
import getpass
import hashlib
import json
import os
import shutil
import sqlite3
from pathlib import Path
import socket
import subprocess
import sys
import threading
import time
from typing import NamedTuple

import agent_supervisor
import collection_coverage
import gap_review
import browser_collector as browser
import hour_counter as core
import activity_segments
import project_scope
import device_authorization
import web_agent_api
import native_collector as native
import passive_activity
import native_official
import operation
import description_builder
import readable_changes
import work_evidence


TASK_NAME = 'HourCounterAgent'
INTERVAL_SECONDS = 300
NATIVE_OFFICIAL_START_DAY = dt.date(2026, 9, 30)
STATE_DIR = Path(os.environ.get('LOCALAPPDATA', str(Path.home()))) / 'HourCounterUnified'
SESSION_PATH = STATE_DIR / 'session.bin'
BROWSER_ACCESS_PATH = STATE_DIR / 'browser-access.bin'
SYNC_NOW = threading.Event()
STATUS_PATH = STATE_DIR / 'agent-status.json'
LOG_PATH = STATE_DIR / 'agent.log'
COMPARISON_REPORT_PATH = STATE_DIR / 'collector-comparison.txt'
APP_DIR = STATE_DIR / 'app'
LEGACY_STATE_DIR = STATE_DIR.with_name('HourCounterPilot')
PID_PATH = STATE_DIR / 'agent.pid'
SUPERVISOR_PID_PATH = STATE_DIR / 'supervisor.pid'
STOP_PATH = STATE_DIR / 'supervisor.stop'
SUPERVISOR_LOCK_PATH = STATE_DIR / 'supervisor.lock'
QUEUE_PATH = STATE_DIR / 'offline-queue.sqlite3'
BROWSER_TOKEN_PATH = STATE_DIR / 'browser-token.bin'
BROWSER_EXTENSION_DIR = APP_DIR / 'browser-extension'
STARTUP_PATH = (Path(os.environ.get('APPDATA', str(Path.home()))) /
                'Microsoft' / 'Windows' / 'Start Menu' / 'Programs' /
                'Startup' / 'HourCounterAgent.vbs')


class DATA_BLOB(ctypes.Structure):
    _fields_ = [('cbData', wintypes.DWORD),
                ('pbData', ctypes.POINTER(ctypes.c_byte))]


CRYPT32 = ctypes.WinDLL('crypt32', use_last_error=True) if os.name == 'nt' else None
KERNEL32 = ctypes.WinDLL('kernel32', use_last_error=True) if os.name == 'nt' else None
if CRYPT32:
    CRYPT32.CryptProtectData.argtypes = [
        ctypes.POINTER(DATA_BLOB), wintypes.LPCWSTR, ctypes.POINTER(DATA_BLOB),
        ctypes.c_void_p, ctypes.c_void_p, wintypes.DWORD,
        ctypes.POINTER(DATA_BLOB)]
    CRYPT32.CryptProtectData.restype = wintypes.BOOL
    CRYPT32.CryptUnprotectData.argtypes = [
        ctypes.POINTER(DATA_BLOB), ctypes.c_void_p, ctypes.POINTER(DATA_BLOB),
        ctypes.c_void_p, ctypes.c_void_p, wintypes.DWORD,
        ctypes.POINTER(DATA_BLOB)]
    CRYPT32.CryptUnprotectData.restype = wintypes.BOOL
    KERNEL32.LocalFree.argtypes = [ctypes.c_void_p]
    KERNEL32.LocalFree.restype = ctypes.c_void_p


def _blob(data):
    buffer = ctypes.create_string_buffer(data)
    return DATA_BLOB(len(data), ctypes.cast(buffer, ctypes.POINTER(ctypes.c_byte))), buffer


def protect(data):
    if os.name != 'nt':
        raise core.SafeError('A sessão automática requer Windows.')
    source, source_buffer = _blob(data)
    output = DATA_BLOB()
    description = 'GestHora session'
    ok = CRYPT32.CryptProtectData(
        ctypes.byref(source), description, None, None, None, 0,
        ctypes.byref(output))
    if not ok:
        raise core.SafeError('O Windows não conseguiu proteger a sessão.')
    try:
        return ctypes.string_at(output.pbData, output.cbData)
    finally:
        KERNEL32.LocalFree(output.pbData)
        del source_buffer


def unprotect(data):
    if os.name != 'nt':
        raise core.SafeError('A sessão automática requer Windows.')
    source, source_buffer = _blob(data)
    output = DATA_BLOB()
    ok = CRYPT32.CryptUnprotectData(
        ctypes.byref(source), None, None, None, None, 0,
        ctypes.byref(output))
    if not ok:
        raise core.SafeError(
            'A sessão salva não pertence a este usuário do Windows. Ative novamente.')
    try:
        return ctypes.string_at(output.pbData, output.cbData)
    finally:
        KERNEL32.LocalFree(output.pbData)
        del source_buffer


def atomic_write(path, data):
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    temporary = path.with_suffix(path.suffix + '.tmp')
    temporary.write_bytes(data)
    os.replace(temporary, path)


class AgentSession(core.Session):
    def __init__(self, data):
        self.headers = {'apikey': core.PUBLIC_KEY}
        self.access = data['access_token']
        self.refresh = data['refresh_token']
        self.expires = float(data.get('expires_at', 0))
        self.user_id = data.get('user_id') or access_token_claims(self.access).get('sub')

    def set_session(self, data):
        super().set_session(data)
        self.user_id = data.get('user', {}).get('id') or access_token_claims(self.access).get('sub')
        payload = json.dumps({
            'access_token': self.access,
            'refresh_token': self.refresh,
            'expires_at': self.expires,
            'user_id': self.user_id,
        }, separators=(',', ':')).encode('utf-8')
        atomic_write(SESSION_PATH, protect(payload))

    def sync_daily_urls(self, device, day, captured, rows):
        if time.time() >= self.expires:
            self.set_session(core.request(
                core.SUPABASE + '/auth/v1/token?grant_type=refresh_token',
                {'refresh_token': self.refresh}, self.headers))
        return core.request(
            core.SUPABASE + '/rest/v1/rpc/ingest_activity_daily_urls',
            {'p_device': device, 'p_day': day.isoformat(),
             'p_captured_at': captured, 'p_rows': rows},
            {**self.headers, 'Authorization': 'Bearer ' + self.access})

    def sync_segment_urls(self, device, captured, rows):
        if time.time() >= self.expires:
            self.set_session(core.request(
                core.SUPABASE + '/auth/v1/token?grant_type=refresh_token',
                {'refresh_token': self.refresh}, self.headers))
        return core.request(
            core.SUPABASE + '/rest/v1/rpc/ingest_activity_segment_urls',
            {'p_device': device, 'p_captured_at': captured, 'p_rows': rows},
            {**self.headers, 'Authorization': 'Bearer ' + self.access})
    @classmethod
    def login(cls, email, password):
        headers = {'apikey': core.PUBLIC_KEY}
        data = core.request(
            core.SUPABASE + '/auth/v1/token?grant_type=password',
            {'email': email, 'password': password}, headers)
        session = cls.__new__(cls)
        session.headers = headers
        session.set_session(data)
        return session

    @classmethod
    def load(cls):
        if not SESSION_PATH.exists():
            raise core.SafeError(
                'Sessão automática ausente. Execute 4-Ativar-Automatico.bat.')
        try:
            data = json.loads(unprotect(SESSION_PATH.read_bytes()))
            return cls(data)
        except (OSError, ValueError, KeyError, json.JSONDecodeError):
            raise core.SafeError(
                'Sessão automática inválida. Execute novamente a ativação.') from None


def access_token_claims(access):
    try:
        payload = access.split('.')[1]
        payload += '=' * (-len(payload) % 4)
        return json.loads(base64.urlsafe_b64decode(payload))
    except (IndexError, ValueError, TypeError, binascii.Error):
        raise core.SafeError('A sessão da extensão é inválida. Entre novamente.') from None


def access_token_expiry(access):
    try:
        return int(access_token_claims(access)['exp'])
    except (KeyError, ValueError, TypeError):
        raise core.SafeError('A sessão da extensão é inválida. Entre novamente.') from None


class BrowserAccessSession:
    """Short-lived browser authorization; no password or refresh token."""

    def __init__(self, data):
        self.access = data['access_token']
        self.expires = float(data['expires_at'])
        self.user_id = data['user_id']
        self.headers = {'apikey': core.PUBLIC_KEY}

    @classmethod
    def load(cls):
        if not BROWSER_ACCESS_PATH.exists():
            raise core.SafeError('Abra a extensão para autorizar este computador.')
        try:
            data = json.loads(unprotect(BROWSER_ACCESS_PATH.read_bytes()))
            session = cls(data)
            if time.time() >= session.expires - 30:
                raise core.SafeError('Abra a extensão para renovar a conexão.')
            return session
        except (OSError, ValueError, KeyError, json.JSONDecodeError):
            raise core.SafeError('A conexão da extensão está inválida. Entre novamente.') from None

    def sync(self, device, day, captured, rows):
        return core.request(
            core.SUPABASE + '/rest/v1/rpc/ingest_activity_day',
            {'p_device': device, 'p_day': day.isoformat(),
             'p_captured_at': captured, 'p_rows': rows},
            {**self.headers, 'Authorization': 'Bearer ' + self.access})

    def sync_segments_v2(self, device, captured, segments):
        return core.request(
            core.SUPABASE + '/rest/v1/rpc/ingest_activity_segments_v2',
            {'p_device': device, 'p_captured_at': captured, 'p_segments': segments},
            {**self.headers, 'Authorization': 'Bearer ' + self.access})

    def close_completed_months(self):
        return core.request(
            core.SUPABASE + '/rest/v1/rpc/close_completed_activity_months', {},
            {**self.headers, 'Authorization': 'Bearer ' + self.access})


_device_authorization_instance = None


def get_device_authorization():
    global _device_authorization_instance
    if _device_authorization_instance is None or _device_authorization_instance.path.parent != STATE_DIR:
        def rpc(name, body):
            return core.request(core.SUPABASE + '/rest/v1/rpc/' + name, body,
                                {'apikey': core.PUBLIC_KEY})
        _device_authorization_instance = device_authorization.DeviceAuthorization(STATE_DIR, protect, unprotect, rpc)
    return _device_authorization_instance


def verify_web_user(access):
    headers = {'apikey': core.PUBLIC_KEY, 'Authorization': 'Bearer ' + access}
    user = core.request(core.SUPABASE + '/auth/v1/user', headers=headers).get('id')
    if not user:
        return None
    profiles = core.request(core.SUPABASE + '/rest/v1/profiles?select=id&active=eq.true&id=eq.' + user, headers=headers)
    if not profiles:
        return None
    # A new web binding must respect existing encrypted legacy ownership too.
    if BROWSER_ACCESS_PATH.exists():
        previous = json.loads(unprotect(BROWSER_ACCESS_PATH.read_bytes()))
        if previous.get('user_id') != user:
            raise web_agent_api.IncompatibleAccount('Conta incompatível com a extensão.')
    if SESSION_PATH.exists() and access_token_claims(AgentSession.load().access).get('sub') != user:
        raise web_agent_api.IncompatibleAccount('Conta incompatível com o agente.')
    return user


def load_sync_session():
    authorization = get_device_authorization()
    if authorization.path.exists():
        return authorization.load_session()
    try:
        return BrowserAccessSession.load()
    except core.SafeError:
        if SESSION_PATH.exists():
            return AgentSession.load()
        raise


def safe_status(state, detail=''):
    payload = {
        'state': state,
        'updated_at': dt.datetime.now(dt.timezone.utc).isoformat(),
        'detail': detail[:240],
    }
    atomic_write(STATUS_PATH, json.dumps(payload, ensure_ascii=False).encode('utf-8'))


def log(message):
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    stamp = dt.datetime.now().astimezone().isoformat(timespec='seconds')
    with LOG_PATH.open('a', encoding='utf-8') as file:
        file.write(f'{stamp} {message[:500]}\n')
    try:
        if LOG_PATH.stat().st_size > 512_000:
            lines = LOG_PATH.read_text(encoding='utf-8').splitlines()[-1000:]
            LOG_PATH.write_text('\n'.join(lines) + '\n', encoding='utf-8')
    except OSError:
        pass


SERVER_WINDOW_DAYS = 7
STALE_CAPTURE = dt.timedelta(minutes=50)


def _resend_captured_at(day, captured, today):
    """Horário de coleta a usar ao reenviar um lote da fila.

    O servidor recusa captured_at com mais de 1 hora ("Coleta expirada").
    Um lote de dia já encerrado é o retrato final daquele dia, então pode ir
    com o horário atual. Hoje e ontem são recoletados e substituídos a cada
    ciclo, mas hoje ainda muda: um lote antigo de hoje mantém o horário
    original para não sobrescrever uma coleta mais recente.
    """
    if day >= today:
        return captured
    try:
        parsed = dt.datetime.fromisoformat(captured)
    except (TypeError, ValueError):
        return captured
    if parsed.tzinfo is None:
        return captured
    now = dt.datetime.now(dt.timezone.utc)
    if now - parsed < STALE_CAPTURE:
        return captured
    return now.isoformat()


class OfflineQueue:
    """Durable queue with DPAPI-encrypted activity payloads."""

    def __init__(self, path=None):
        self.path = Path(path or QUEUE_PATH)
        self.path.parent.mkdir(parents=True, exist_ok=True)
        self.db = sqlite3.connect(self.path, timeout=15)
        self.db.execute('pragma journal_mode=wal')
        self.db.execute('pragma synchronous=full')
        self.db.execute("""
            create table if not exists sync_batches (
                day text primary key,
                device_id text not null,
                captured_at text not null,
                payload blob not null,
                queued_at text not null,
                attempts integer not null default 0,
                last_error text
            )
        """)
        self.db.commit()

    def close(self):
        self.db.close()

    def enqueue(self, device, day, captured, rows):
        payload = protect(json.dumps(rows, ensure_ascii=False,
                                     separators=(',', ':')).encode('utf-8'))
        queued = dt.datetime.now(dt.timezone.utc).isoformat()
        self.db.execute("""
            insert into sync_batches(day,device_id,captured_at,payload,queued_at,attempts,last_error)
            values(?,?,?,?,?,0,null)
            on conflict(day) do update set
              device_id=excluded.device_id,
              captured_at=excluded.captured_at,
              payload=excluded.payload,
              queued_at=excluded.queued_at,
              attempts=0,
              last_error=null
        """, (day.isoformat(), device, captured, payload, queued))
        self.db.commit()

    def pending_count(self):
        return int(self.db.execute('select count(*) from sync_batches').fetchone()[0])

    def flush(self, session):
        synchronized = 0
        failed = []
        batches = self.db.execute("""
            select day,device_id,captured_at,payload
            from sync_batches order by day
        """).fetchall()
        today = dt.date.today()
        for day_text, device, captured, encrypted in batches:
            try:
                day = dt.date.fromisoformat(day_text)
                if day < today - dt.timedelta(days=SERVER_WINDOW_DAYS):
                    # O servidor recusa para sempre ("Data fora dos últimos 7 dias").
                    self.db.execute('delete from sync_batches where day=?', (day_text,))
                    self.db.commit()
                    log(f'{day_text}: lote descartado da fila; o servidor só aceita os últimos {SERVER_WINDOW_DAYS} dias.')
                    continue
                rows = json.loads(unprotect(encrypted).decode('utf-8'))
                captured = _resend_captured_at(day, captured, today)
                synchronized += int(session.sync(device, day, captured, rows))
                url_rows = [{
                    'minute_start': row['minute_start'],
                    'active_seconds': row['active_seconds'],
                    'context_key': row['context_key'],
                    'context_label': row['context_label'],
                    'source_url': row['source_url'],
                } for row in rows if row.get('source_url')]
                if url_rows:
                    sync_urls = getattr(session, 'sync_daily_urls', None)
                    if callable(sync_urls):
                        try:
                            sync_urls(device, day, captured, url_rows)
                        except core.SafeError as url_error:
                            log(f'{day}: captura aceita; URLs pendentes para nova sincronização: {url_error}')
                self.db.execute('delete from sync_batches where day=?', (day_text,))
                self.db.commit()
            except (core.SafeError, OSError, ValueError, json.JSONDecodeError) as exc:
                self.db.execute("""
                    update sync_batches
                    set attempts=attempts+1,last_error=?
                    where day=?
                """, (str(exc)[:240], day_text))
                self.db.commit()
                failed.append(f'{day_text} permanece na fila offline: {exc}')
        return synchronized, failed


def device_registered_path():
    """O marcador fica ao lado da fila, não num STATE_DIR fixo.

    Assim um teste que já isola QUEUE_PATH isola também o marcador, em vez de
    escrever no diretório de estado real da máquina de quem roda a suíte. Em
    produção o caminho é o mesmo, porque QUEUE_PATH vive dentro de STATE_DIR.
    """
    return QUEUE_PATH.parent / 'device-registered.marker'


def ensure_device_registered(session, device):
    """Uma sonda V1 de lote vazio, só até funcionar uma vez.

    O ingest_activity_day registra o dispositivo incondicionalmente antes de
    validar as linhas, então um lote vazio é um jeito inofensivo de garantir
    que capture_devices já tenha este computador antes de qualquer chamada V2
    precisar dele — o V2 não tem efeito colateral de registro próprio.
    """
    marker = device_registered_path()
    if marker.exists():
        return
    today = dt.datetime.now().astimezone().date()
    captured = dt.datetime.now(dt.timezone.utc).isoformat()
    session.sync(device, today, captured, [])
    atomic_write(marker, b'1')


DESCRIPTION_INTERVAL_SECONDS = 600
MAX_DESCRIPTION_ROWS = 200
# Só em memória: 'next_at' e, por dia, o último lote aceito e os cortes usados.
_descriptions = {}


VSCODE_STORAGE_DIR = os.path.expandvars(r'%APPDATA%\Code\User\workspaceStorage')
RECENT_FILES_DIR = os.path.expandvars(r'%APPDATA%\Microsoft\Windows\Recent')


EVIDENCE_BUDGET_SECONDS = 15


def _evidence_for(storage_dir, recent_dir, budget=EVIDENCE_BUDGET_SECONDS):
    """O que foi feito em cada contexto, em texto legível. Caminhos nunca saem daqui.

    budget: teto de tempo do ciclo inteiro; esgotado, os demais contextos saem sem evidência.
    """
    deadline = time.monotonic() + budget
    paths = work_evidence.workspace_paths(storage_dir)
    cache = {}
    recent = []

    def readable(mapping):
        # Item por item: um nome sensível não pode apagar a linha inteira.
        return {k: v for k, v in mapping.items() if not description_builder._sensitive_text(v)}

    def collect(key, label, first, last):
        if key.startswith('app:code.exe:'):
            project = str(label or '').rsplit(' - ', 1)[0].strip()
            path = paths.get(project.lower())
            if not path:
                return None
            found = work_evidence.git_evidence(path, first, last)
            if found:
                commits = [readable_changes.commit_subject(c) for c in found.commits]
                pending, touched = found.pending, found.pending + found.committed
            else:
                commits, pending = [], work_evidence.folder_changes(path, first, last)
                touched = pending
            names = work_evidence.load_names(path)
            sensitive = {k for k, v in names.items() if description_builder._sensitive_text(v)}
            sentences = readable(work_evidence.migration_sentences(path, touched))
            names = readable(names)
            # Arquivo com nome sensível sai da lista em vez de virar "parte do sistema".
            pending = [p for p in pending if not any(p.lower().startswith(k.lower()) for k in sensitive)]
            changed = readable_changes.describe_changes(pending, names, sentences)[0]
            database = readable_changes.describe_changes(touched, names, sentences)[1]
            if not (commits or changed or database):
                return None
            return description_builder.Evidence(project, commits, changed, database, {})
        if not recent:
            recent.append(work_evidence.recent_index(recent_dir))
        files = work_evidence.recent_files_in(recent[0], first, last)
        return description_builder.Evidence('', [], '', '', files) if files else None

    def provider(key, label, first, last):
        index = (key, label, first, last)
        if index not in cache and time.monotonic() > deadline:
            return None
        if index not in cache:
            try:
                cache[index] = collect(key, label, first, last)
            except Exception:
                cache[index] = None  # evidência é extra; nunca atrapalha a descrição
        return cache[index]

    return provider


def _describe_day(session, device, day):
    pieces = []
    native_official.iter_pieces(
        QUEUE_PATH, day, unprotect, core,
        title_sink=lambda *row: pieces.append(description_builder.Piece(*row)))
    state = _descriptions.setdefault(day, {'cuts': {}, 'digest': None})
    evidence = _evidence_for(VSCODE_STORAGE_DIR, RECENT_FILES_DIR)
    # No máximo um reenvio: o servidor informa registros feitos ou devolvidos
    # depois do corte que este agente conhecia.
    for _ in range(2):
        rows = description_builder.build(pieces, {
            key: dt.datetime.fromisoformat(value) for key, value in state['cuts'].items()}, evidence)
        rows = sorted(rows, key=lambda row: -row['active_seconds'])[:MAX_DESCRIPTION_ROWS]
        digest = hashlib.sha256(json.dumps(rows, sort_keys=True).encode('utf-8')).hexdigest()
        # Lote vazio não altera nada no servidor; serve para ler os cortes.
        batch = [] if digest == state['digest'] else rows
        result = session.sync_descriptions(
            device, day, dt.datetime.now(dt.timezone.utc).isoformat(), batch)
        state['digest'] = digest
        cuts = result.get('registered_until') or {}
        if cuts == state['cuts']:
            return
        state['cuts'] = cuts


def sync_descriptions(session, device, days, now):
    """Envia rascunhos de descrição. Nunca interrompe a captura de horas."""
    if not days or not isinstance(session, device_authorization.DeviceSession):
        return
    if now < _descriptions.get('next_at', now):
        return
    _descriptions['next_at'] = now + DESCRIPTION_INTERVAL_SECONDS
    for old in [key for key in _descriptions if key != 'next_at' and key not in days]:
        del _descriptions[old]
    for day in days:
        try:
            _describe_day(session, device, day)
        except core.SafeError as exc:
            log(f'{day}: descrições pendentes: {exc}')
        except Exception as exc:
            # Só o tipo: a mensagem poderia conter um título.
            log(f'{day}: descrições pendentes: {type(exc).__name__}')


# Só em memória: 'next_at' e, por dia, o último lote aceito.
_operation = {}


def sync_operation(session, device, days, now):
    """Envia operando/visualizando. Nunca interrompe a captura de horas."""
    if not days or not isinstance(session, device_authorization.DeviceSession):
        return
    if now < _operation.get('next_at', now):
        return
    _operation['next_at'] = now + DESCRIPTION_INTERVAL_SECONDS
    for old in [key for key in _operation if key != 'next_at' and key not in days]:
        del _operation[old]
    for day in days:
        try:
            bands = operation.intervals(QUEUE_PATH, day)
            pieces = native_official.iter_pieces(QUEUE_PATH, day, unprotect, core)[0]
            rows = operation.summarize(pieces, bands)
            digest = hashlib.sha256(json.dumps(rows, sort_keys=True).encode('utf-8')).hexdigest()
            if not rows or digest == _operation.get(day):
                continue
            session.sync_operation(device, day, dt.datetime.now(dt.timezone.utc).isoformat(), rows)
            _operation[day] = digest
        except core.SafeError as exc:
            log(f'{day}: operação pendente: {exc}')
        except Exception as exc:
            log(f'{day}: operação pendente: {type(exc).__name__}')


def sync_days(session, hostname, scope=None):
    today = dt.datetime.now().astimezone().date()
    device = core.device_id()
    account = getattr(session, 'user_id', None)
    try:
        ensure_device_registered(session, device)
    except core.SafeError:
        pass  # sem rede ou sem login ainda; tentado de novo no próximo ciclo
    collected = 0
    pending = []
    queue = OfflineQueue()
    comparison_store = native.NativeStore(QUEUE_PATH, protect, unprotect)
    browser_store = browser.BrowserStore(QUEUE_PATH, protect)
    identity_store = activity_segments.SegmentIdentityStore(QUEUE_PATH)
    latest_comparison = None
    v1_days = []
    try:
        for day in (today - dt.timedelta(days=1), today):
            try:
                # V1 e V2 jamais tocam o mesmo dia: o servidor recusa, e a
                # decisao e tomada uma vez por dia, aqui.
                day_start = dt.datetime.combine(day, dt.time(), dt.datetime.now().astimezone().tzinfo)
                day_end = day_start + dt.timedelta(days=1)
                scope_segments = [
                    entry for entry in (scope.segments(account, device, since=day_start.timestamp(),
                                                       until=day_end.timestamp())
                                        if scope and account else [])
                    if entry.get('project_id') is not None]
                if scope_segments:
                    segments, captured = activity_segments.build_day_payload(
                        QUEUE_PATH, day, unprotect, core, scope_segments,
                        identity_store, device)
                    if not segments:
                        pending.append(f'{day}: sem evidência de projeto nesse dia')
                        continue
                    session.sync_segments_v2(device, captured, segments)
                    url_rows = [{'segment_id': row['segment_id'], 'source_url': row['source_url']}
                                for row in segments if row.get('source_url')]
                    if url_rows:
                        try:
                            session.sync_segment_urls(device, captured, url_rows)
                        except core.SafeError as url_error:
                            log(f'{day}: captura V2 aceita; URLs pendentes para nova sincronização: {url_error}')
                    collected += 1
                    log(f'{day}: captura V2 com sessão de projeto; {len(segments)} segmento(s).')
                    continue
                native_rows, captured, coverage = native_official.collect(
                    QUEUE_PATH, day, unprotect, core)
                activitywatch_rows = None
                aw_captured = None
                try:
                    with socket.create_connection(('127.0.0.1', 5600), timeout=0.3):
                        activitywatch_available = True
                except OSError:
                    activitywatch_available = False
                if activitywatch_available:
                    try:
                        activitywatch_rows, aw_captured = core.collect(day, hostname)
                        latest_comparison = comparison_store.compare(
                            day, activitywatch_rows, browser_store.summary(day))
                    except core.SafeError as exc:
                        log(f'{day}: comparação ActivityWatch indisponível: {exc}')
                if day >= NATIVE_OFFICIAL_START_DAY:
                    if not native_rows:
                        pending.append(f'{day}: sem atividade nativa observada')
                        continue
                    rows = native_rows
                    source = 'GestHora'
                elif activitywatch_rows is not None:
                    rows, captured = activitywatch_rows, aw_captured
                    source = 'ActivityWatch (histórico anterior)'
                else:
                    pending.append(f'{day}: sem atividade disponível')
                    continue
                queue.enqueue(device, day, captured, rows)
                if source == 'GestHora':
                    v1_days.append(day)
                collected += 1
                log(f'{day}: fonte oficial {source}; {len(rows)} registro(s).')
            except core.SafeError as exc:
                pending.append(f'{day}: {exc}')

        synchronized, failed = queue.flush(session)
        pending.extend(failed)

        queued = queue.pending_count()
        if not collected and not synchronized and not queued:
            raise core.SafeError(' | '.join(pending))

        archived = 0
        if not queued:
            closure = session.close_completed_months()
            archived = int(closure.get('archived_months', 0)) if isinstance(closure, dict) else 0

        detail = f'{synchronized} registros sincronizados'
        if queued:
            detail += f'; {queued} lote(s) na fila offline'
        if archived:
            detail += f'; {archived} mês fechado'
        if pending and not queued:
            detail += f'; {len(pending)} coleta(s) pendente(s)'
        if latest_comparison and latest_comparison['native_coverage_seconds'] >= 1800:
            detail += f"; equivalência {latest_comparison['equivalence_percent']:.0f}%"
        safe_status('pending' if queued else 'online', detail)
        log(f'Sincronização concluída: {detail}.')
        sync_descriptions(session, device, v1_days, time.monotonic())
        sync_operation(session, device, v1_days, time.monotonic())
    finally:
        comparison_store.close()
        identity_store.close()
        queue.close()


def same_account_access_token(browser_access):
    if not browser_access:
        return False
    session = AgentSession.load()
    if time.time() >= session.expires:
        session.set_session(core.request(
            core.SUPABASE + '/auth/v1/token?grant_type=refresh_token',
            {'refresh_token': session.refresh}, session.headers))
    endpoint = core.SUPABASE + '/auth/v1/user'
    headers = {'apikey': core.PUBLIC_KEY}
    agent_user = core.request(
        endpoint, headers={**headers, 'Authorization': 'Bearer ' + session.access})
    browser_user = core.request(
        endpoint, headers={**headers, 'Authorization': 'Bearer ' + browser_access})
    return bool(agent_user.get('id') and agent_user['id'] == browser_user.get('id'))


class BrowserAuthorization(NamedTuple):
    """Result of authorize_browser_access_detailed().

    reason is None on success, otherwise one of:
    'missing_token', 'invalid_token', 'expired_token',
    'account_mismatch', 'network_error'.

    Known limitation (confirmed against a live agent): core.request()
    converts every non-2xx HTTP response from Supabase, including a 401
    for a malformed/invalid token, into a generic SafeError and discards
    the original status code. That means a genuinely invalid token and a
    real network/timeout failure both surface here as 'network_error' —
    'invalid_token' is reachable only when Supabase answers 200 without
    a user id. Distinguishing them precisely would require threading the
    HTTP status code out of core.request(), which is out of scope here
    since that helper is shared by sync, token refresh and other call
    sites. 'network_error' still maps to a safe, non-misleading message
    in the extension (a generic technical-error state), so this does not
    regress the account_mismatch / expired_token / missing_token cases
    that ARE distinguished precisely.
    """
    success: bool
    reason: str | None = None


def authorize_browser_access_detailed(browser_access):
    if not browser_access:
        return BrowserAuthorization(False, 'missing_token')
    headers = {'apikey': core.PUBLIC_KEY,
               'Authorization': 'Bearer ' + browser_access}
    try:
        user = core.request(core.SUPABASE + '/auth/v1/user', headers=headers)
        user_id = user.get('id')
        if not user_id:
            return BrowserAuthorization(False, 'invalid_token')
        expiry = access_token_expiry(browser_access)
        if expiry <= time.time() + 60:
            return BrowserAuthorization(False, 'expired_token')
        owner = get_device_authorization().status().get('user_id')
        if owner and owner != user_id:
            return BrowserAuthorization(False, 'account_mismatch')
        if BROWSER_ACCESS_PATH.exists():
            previous = json.loads(unprotect(BROWSER_ACCESS_PATH.read_bytes()))
            if previous.get('user_id') != user_id:
                return BrowserAuthorization(False, 'account_mismatch')
        if SESSION_PATH.exists():
            prior = AgentSession.load()
            if access_token_claims(prior.access).get('sub') != user_id:
                return BrowserAuthorization(False, 'account_mismatch')
        payload = json.dumps({
            'user_id': user_id, 'access_token': browser_access,
            'expires_at': expiry,
        }, separators=(',', ':')).encode('utf-8')
        atomic_write(BROWSER_ACCESS_PATH, protect(payload))
        safe_status('starting', 'Conta autorizada pela extensão')
        SYNC_NOW.set()
        return BrowserAuthorization(True, None)
    except (core.SafeError, OSError, ValueError, KeyError):
        return BrowserAuthorization(False, 'network_error')


def authorize_browser_access(browser_access):
    """Backward-compatible boolean wrapper around the detailed check.

    Existing callers (tests, internal code) that only need a yes/no
    answer keep working. New callers that need to report a specific
    cause to the browser extension should call
    authorize_browser_access_detailed() instead.
    """
    return authorize_browser_access_detailed(browser_access).success


def local_sync_state():
    try:
        return json.loads(STATUS_PATH.read_text(encoding='utf-8')).get('state', 'unknown')
    except (OSError, ValueError, TypeError):
        return 'unknown'


def local_gap_summary(day_text):
    day = dt.date.fromisoformat(day_text)
    summary = collection_coverage.summarize_day(
        QUEUE_PATH, day, device_id=core.device_id())
    aw_rows = []
    if summary['gaps']:
        try:
            aw_rows, _ = core.collect(day, socket.gethostname())
        except (core.SafeError, OSError, ValueError):
            pass
    for gap in summary['gaps']:
        suggestion = gap_review.suggest_gap(
            day, dt.datetime.fromisoformat(gap['started_at']),
            dt.datetime.fromisoformat(gap['ended_at']), socket.gethostname(),
            aw_rows)
        if suggestion:
            gap['suggestion'] = suggestion
    return summary


def make_scope_provider(scope, device, account_provider=None):
    """Um BoundScope por chamada, sempre do único dispositivo desta instalação.

    O produto registra um computador por pessoa, verificado no servidor, então
    usar o mesmo identificador opaco como conta e como dispositivo já isola as
    linhas do project_scope. Assim o servidor HTTP não precisa conhecer o id
    real do usuário no Supabase, que pode nem existir quando ele sobe.
    """
    def provider():
        account = account_provider() if account_provider else device
        return project_scope.BoundScope(scope, account, device) if account else None
    return provider


def run_agent():
    atomic_write(PID_PATH, str(os.getpid()).encode('ascii'))
    hostname = socket.gethostname()
    safe_status('starting', 'Iniciando coletores')
    log('Agente iniciado com GestHora como fonte oficial; ActivityWatch é opcional para comparação e fallback.')
    collector = native.NativeStore(QUEUE_PATH, protect, unprotect)
    browser_store = browser.BrowserStore(QUEUE_PATH, protect, unprotect)
    browser_token = browser.load_or_create_token(
        BROWSER_TOKEN_PATH, protect, unprotect)
    scope = project_scope.ProjectScope(QUEUE_PATH)
    def passive_provider(action, payload):
        # HTTP runs on another thread: give each request its own SQLite handle.
        local = native.NativeStore(QUEUE_PATH, protect, unprotect)
        try:
            if action == 'list':
                active = {item['session_id'] for item in browser_store.current_media()}
                return {'periods': local.overlaps(payload['day'], active_sessions=active)}
            result = local.choose_overlap(payload['day'], payload['id'], payload['choice'])
            SYNC_NOW.set()
            return result
        finally:
            local.close()
    browser_server = browser.start_server(browser_store, browser_token,
                                          account_matches=authorize_browser_access_detailed, status_provider=local_sync_state,
                                          gap_provider=local_gap_summary,
                                          passive_provider=passive_provider,
                                          scope_provider=make_scope_provider(scope, core.device_id(), lambda: getattr(load_sync_session(), 'user_id', None)),
                                          handler_wrapper=lambda legacy: web_agent_api.make_web_handler(
                                              legacy, get_device_authorization(), verify_web_user, core.device_id(),
                                              sync_state_provider=local_sync_state,
                                              passive_provider=passive_provider))
    log('Receptor local do navegador iniciado em 127.0.0.1.')
    operations = None
    next_sync = 0.0
    next_passive_resolution = 0.0
    try:
        while True:
            media_sessions = []
            try:
                media_sessions = browser_store.current_media()
                observation = passive_activity.arbitrate(
                    native.observe(), media_sessions,
                    collector.last_signature[2] if collector.last_signature else '')
                collector.record(observation)
            except Exception as exc:
                observation = None
                log(f'Coletor nativo pendente: {type(exc).__name__}')
            if operations is None:
                try:
                    operations = operation.OperationStore(QUEUE_PATH)
                except Exception as exc:
                    operations = False  # sem medição nesta execução; as horas seguem
                    log(f'Operação pendente: {type(exc).__name__}')
            if operations and observation is not None:
                try:
                    operations.record(observation)
                except Exception as exc:
                    log(f'Operação pendente: {type(exc).__name__}')
            now = time.monotonic()
            if now >= next_passive_resolution:
                try:
                    active = {item['session_id'] for item in media_sessions}
                    if collector.resolve_short_overlaps(active):
                        SYNC_NOW.set()
                except Exception as exc:
                    log(f'Resolução passiva pendente: {type(exc).__name__}')
                next_passive_resolution = now + 30
            if now >= next_sync or SYNC_NOW.is_set():
                SYNC_NOW.clear()
                try:
                    session = load_sync_session()
                    if isinstance(session, device_authorization.DeviceSession):
                        session.heartbeat()
                    sync_days(session, hostname, scope)
                except core.SafeError as exc:
                    safe_status('pending', str(exc))
                    log(f'Pendente: {exc}')
                except Exception as exc:
                    safe_status('error', 'Falha inesperada; consulte o diagnóstico.')
                    log(f'Falha inesperada: {type(exc).__name__}')
                next_sync = now + INTERVAL_SECONDS
            time.sleep(native.POLL_SECONDS)
    finally:
        browser_server.shutdown()
        scope.close()
        if operations:
            operations.close()
        collector.close()


def pythonw_path():
    executable = Path(sys.executable)
    candidate = executable.with_name('pythonw.exe')
    return candidate if candidate.exists() else executable


def launch_command(installed_agent, action='run'):
    if getattr(sys, 'frozen', False):
        return [str(installed_agent), action]
    return [str(pythonw_path()), str(installed_agent), action]


def install_executable(source_agent, installed_agent):
    """Copy an update atomically; leave an identical installed EXE untouched."""
    if installed_agent.exists() and filecmp.cmp(
            source_agent, installed_agent, shallow=False):
        return
    staged = installed_agent.with_name(
        f'{installed_agent.stem}-{os.getpid()}.new.exe')
    shutil.copy2(source_agent, staged)
    try:
        for attempt in range(40):
            try:
                os.replace(staged, installed_agent)
                return
            except PermissionError:
                if attempt == 39:
                    raise core.SafeError(
                        'O agente anterior ainda está encerrando. '
                        'Aguarde alguns segundos e tente instalar novamente.')
                time.sleep(0.25)
    finally:
        staged.unlink(missing_ok=True)

def wait_for_agent_ready(process, timeout=15):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if process.poll() is not None:
            return False
        try:
            with socket.create_connection(('127.0.0.1', 5601), timeout=0.5):
                return True
        except OSError:
            time.sleep(0.25)
    return False


def task_command(script_path=None):
    script = Path(script_path or __file__).resolve()
    return f'"{pythonw_path()}" "{script}" run'


def stop_running_agent():
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    STOP_PATH.write_text('stop', encoding='ascii')
    for path in (SUPERVISOR_PID_PATH, PID_PATH):
        if not path.exists():
            continue
        try:
            pid = int(path.read_text(encoding='ascii').strip())
            if pid != os.getpid():
                subprocess.run(['taskkill', '/PID', str(pid), '/F'],
                               capture_output=True, text=True)
        except (OSError, ValueError):
            pass
        path.unlink(missing_ok=True)
    stop_legacy_agent()


def stop_legacy_agent():
    """Stop the pre-unified agent only when its PID still owns its script."""
    legacy_pid_path = LEGACY_STATE_DIR / 'agent.pid'
    try:
        pid = int(legacy_pid_path.read_text(encoding='ascii').strip())
    except (OSError, ValueError):
        return
    if pid == os.getpid() or os.name != 'nt':
        return
    expected_script = str(LEGACY_STATE_DIR / 'app' / 'hour_counter_agent.py').lower()
    command = ("(Get-CimInstance Win32_Process -Filter 'ProcessId={0}' "
               "-ErrorAction SilentlyContinue).CommandLine").format(pid)
    try:
        result = subprocess.run(
            ['powershell.exe', '-NoProfile', '-NonInteractive', '-Command', command],
            capture_output=True, text=True, timeout=10,
            creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))
    except (OSError, subprocess.TimeoutExpired):
        return
    if result.returncode != 0 or expected_script not in result.stdout.lower():
        return
    stopped = subprocess.run(
        ['taskkill', '/PID', str(pid), '/F'], capture_output=True, text=True,
        creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))
    if stopped.returncode == 0:
        legacy_pid_path.unlink(missing_ok=True)


def run_supervisor():
    lock = agent_supervisor.SingleInstance(SUPERVISOR_LOCK_PATH)
    if not lock.acquire():
        return
    try:
        atomic_write(SUPERVISOR_PID_PATH, str(os.getpid()).encode('ascii'))
        installed = Path(sys.executable) if getattr(sys, 'frozen', False) else Path(__file__)
        flags = getattr(subprocess, 'CREATE_NO_WINDOW', 0) | getattr(subprocess, 'DETACHED_PROCESS', 0)
        def spawn():
            return subprocess.Popen(launch_command(installed, 'run'),
                                    creationflags=flags, close_fds=True)
        agent_supervisor.supervise(
            spawn, STOP_PATH.exists, safe_status, time.sleep, time.monotonic)
    finally:
        SUPERVISOR_PID_PATH.unlink(missing_ok=True)
        lock.release()


def install():
    print('Ativação automática do GestHora')
    print('Entre no site GestHora e autorize este computador para conectar a conta.')
    stop_running_agent()
    for _ in range(6):
        try:
            with socket.create_connection(('127.0.0.1', 5601), timeout=0.25):
                time.sleep(0.25)
        except OSError:
            break
    else:
        raise core.SafeError(
            'Outra versão do agente usa a conexão local. Desative-a antes de instalar.')
    APP_DIR.mkdir(parents=True, exist_ok=True)
    if getattr(sys, 'frozen', False):
        source_agent = Path(sys.executable).resolve()
        installed_agent = APP_DIR / 'HourCounter-Windows.exe'
        if source_agent != installed_agent.resolve():
            install_executable(source_agent, installed_agent)
    else:
        source_agent = Path(__file__).resolve()
        source_core = source_agent.with_name('hour_counter.py')
        source_native = source_agent.with_name('native_collector.py')
        source_passive = source_agent.with_name('passive_activity.py')
        source_official = source_agent.with_name('native_official.py')
        source_supervisor = source_agent.with_name('agent_supervisor.py')
        source_coverage = source_agent.with_name('collection_coverage.py')
        source_gap_review = source_agent.with_name('gap_review.py')
        source_browser = source_agent.with_name('browser_collector.py')
        source_segments = source_agent.with_name('activity_segments.py')
        source_scope = source_agent.with_name('project_scope.py')
        source_device = source_agent.with_name('device_authorization.py')
        source_web_api = source_agent.with_name('web_agent_api.py')
        source_extension = source_agent.with_name('browser-extension')
        if (not source_core.exists() or not source_native.exists()
                or not source_passive.exists()
                or not source_official.exists() or not source_supervisor.exists()
                or not source_coverage.exists() or not source_gap_review.exists()
                or not source_browser.exists() or not source_segments.exists()
                or not source_scope.exists() or not source_device.exists()
                or not source_web_api.exists() or not source_extension.exists()):
            raise core.SafeError('Arquivos do agente não foram encontrados ao lado do instalador.')
        installed_agent = APP_DIR / 'hour_counter_agent.py'
        installed_core = APP_DIR / 'hour_counter.py'
        installed_native = APP_DIR / 'native_collector.py'
        installed_passive = APP_DIR / 'passive_activity.py'
        installed_official = APP_DIR / 'native_official.py'
        installed_supervisor = APP_DIR / 'agent_supervisor.py'
        installed_coverage = APP_DIR / 'collection_coverage.py'
        installed_gap_review = APP_DIR / 'gap_review.py'
        installed_browser = APP_DIR / 'browser_collector.py'
        installed_segments = APP_DIR / 'activity_segments.py'
        installed_scope = APP_DIR / 'project_scope.py'
        if source_agent.resolve() != installed_agent.resolve():
            shutil.copy2(source_agent, installed_agent)
        if source_core.resolve() != installed_core.resolve():
            shutil.copy2(source_core, installed_core)
        if source_native.resolve() != installed_native.resolve():
            shutil.copy2(source_native, installed_native)
        if source_passive.resolve() != installed_passive.resolve():
            shutil.copy2(source_passive, installed_passive)
        if source_official.resolve() != installed_official.resolve():
            shutil.copy2(source_official, installed_official)
        if source_supervisor.resolve() != installed_supervisor.resolve():
            shutil.copy2(source_supervisor, installed_supervisor)
        if source_coverage.resolve() != installed_coverage.resolve():
            shutil.copy2(source_coverage, installed_coverage)
        if source_gap_review.resolve() != installed_gap_review.resolve():
            shutil.copy2(source_gap_review, installed_gap_review)
        if source_browser.resolve() != installed_browser.resolve():
            shutil.copy2(source_browser, installed_browser)
        if source_segments.resolve() != installed_segments.resolve():
            shutil.copy2(source_segments, installed_segments)
        if source_scope.resolve() != installed_scope.resolve():
            shutil.copy2(source_scope, installed_scope)
        for extra in (source_device, source_web_api):
            target = APP_DIR / extra.name
            if extra.resolve() != target.resolve():
                shutil.copy2(extra, target)
        if source_extension.resolve() != BROWSER_EXTENSION_DIR.resolve():
            shutil.copytree(source_extension, BROWSER_EXTENSION_DIR, dirs_exist_ok=True)
    STOP_PATH.unlink(missing_ok=True)
    STARTUP_PATH.parent.mkdir(parents=True, exist_ok=True)
    launch = ' '.join(f'"{part}"' for part in launch_command(installed_agent, 'supervise'))
    escaped = launch.replace('"', '""')
    STARTUP_PATH.write_text(
        'Set shell = CreateObject("WScript.Shell")\n'
        f'shell.Run "{escaped}", 0, False\n', encoding='utf-8')
    creationflags = getattr(subprocess, 'CREATE_NO_WINDOW', 0) | getattr(subprocess, 'DETACHED_PROCESS', 0)
    safe_status('starting', 'Agente registrado na inicialização do Windows')
    process = subprocess.Popen(launch_command(installed_agent, 'supervise'),
                               creationflags=creationflags, close_fds=True)
    if not wait_for_agent_ready(process):
        raise core.SafeError(
            f'O agente foi instalado, mas não iniciou. Consulte o diagnóstico em {LOG_PATH}.')
    print('Agente ativado. Ele sincronizará automaticamente a cada 5 minutos.')


def uninstall():
    if STARTUP_PATH.exists():
        STARTUP_PATH.unlink()
    stop_running_agent()
    if SESSION_PATH.exists():
        SESSION_PATH.unlink()
    if BROWSER_ACCESS_PATH.exists():
        BROWSER_ACCESS_PATH.unlink()
    safe_status('disabled', 'Inicialização automática desativada')
    print('Agente automático desativado e sessão local removida.')


def show_status():
    print('GestHora Agent')
    print('Inicialização automática:', 'ativa' if STARTUP_PATH.exists() else 'desativada')
    if STATUS_PATH.exists():
        try:
            status = json.loads(STATUS_PATH.read_text(encoding='utf-8'))
            print('Estado:', status.get('state', 'desconhecido'))
            print('Atualizado em:', status.get('updated_at', 'desconhecido'))
            print('Detalhe:', status.get('detail', ''))
        except (OSError, ValueError):
            print('Estado: arquivo local inválido')
    else:
        print('Estado: ainda sem execução registrada')
    queue = OfflineQueue()
    try:
        print('Lotes aguardando envio:', queue.pending_count())
    finally:
        queue.close()
def format_report_time(seconds):
    seconds = max(0, float(seconds or 0))
    minutes = int(seconds / 60)
    hours, remainder = divmod(minutes, 60)
    return f'{hours}h {remainder:02d}min' if hours else f'{minutes}min'


def build_comparison_report(rows):
    lines = [
        'COMPARAÇÃO LOCAL — ACTIVITYWATCH X GestHora',
        'Os dados do coletor próprio permanecem locais e não alteram as horas.',
    ]
    if not rows:
        lines.append('Ainda não há comparação. Aguarde o próximo ciclo automático.')
        return '\n'.join(lines)
    state_names = {
        'active': 'Ativo',
        'idle': 'Inativo',
        'locked': 'Tela bloqueada',
        'private': 'Janela privada',
        'no_window': 'Sem janela',
        'unsupported': 'Não suportado',
    }
    for row in rows:
        coverage = float(row['native_coverage_seconds'] or 0)
        details = row.get('details') or {}
        aw_apps = details.get('activitywatch_apps') or {}
        own_apps = details.get('native_apps') or {}
        states = details.get('native_states') or {}
        observed = sum(float(value or 0) for value in states.values())
        sample = 'AMOSTRA DISPONÍVEL' if observed >= 1800 else 'AMOSTRA INICIAL'
        lines.extend([
            '',
            f"DATA: {row['day']} — {sample}",
            f"Intervalo entre primeiro e último registro: {format_report_time(coverage)}",
            f"Tempo efetivamente observado: {format_report_time(observed)}",
            f"Tempo sem observação contabilizada: {format_report_time(max(0, coverage - observed))}",
            f"ActivityWatch: {format_report_time(row['activitywatch_seconds'])}",
            f"GestHora: {format_report_time(row['native_seconds'])}",
            f"Diferença: {row['difference_seconds'] / 60:+.1f}min",
            f"Equivalência dos totais (não dos intervalos): {row['equivalence_percent']:.1f}%",
        ])
        if states:
            lines.append('Estados observados pelo GestHora:')
            for state, seconds in sorted(
                    states.items(), key=lambda item: item[1], reverse=True):
                lines.append(
                    f"  {state_names.get(state, state)}: "
                    f"{format_report_time(seconds)}")
        differences = []
        for app in set(aw_apps) | set(own_apps):
            aw_seconds = float(aw_apps.get(app, 0) or 0)
            own_seconds = float(own_apps.get(app, 0) or 0)
            delta = own_seconds - aw_seconds
            if abs(delta) >= 15:
                differences.append((abs(delta), app, aw_seconds,
                                    own_seconds, delta))
        differences.sort(reverse=True)
        if differences:
            lines.append('Empresas diferenças por aplicativo:')
            for _, app, aw_seconds, own_seconds, delta in differences[:10]:
                lines.append(
                    f"  {app}: ActivityWatch {format_report_time(aw_seconds)} | "
                    f"GestHora {format_report_time(own_seconds)} | "
                    f"{delta / 60:+.1f}min")
        else:
            lines.append('Sem diferenças relevantes por aplicativo nesta amostra.')
        browser_data = details.get('browser_comparison') or {}
        if browser_data:
            lines.extend([
                'Comparação do navegador por domínio:',
                f"  ActivityWatch: {format_report_time(browser_data.get('activitywatch_seconds', 0))}",
                f"  Extensão GestHora: {format_report_time(browser_data.get('extension_seconds', 0))}",
                f"  Diferença: {float(browser_data.get('difference_seconds', 0)) / 60:+.1f}min",
                f"  Equivalência: {float(browser_data.get('equivalence_percent', 0)):.1f}%",
                f"  Eventos locais analisados: {int(browser_data.get('event_count', 0))}",
            ])
            aw_sites = browser_data.get('activitywatch_sites') or {}
            extension_sites = browser_data.get('extension_sites') or {}
            site_differences = []
            for site in set(aw_sites) | set(extension_sites):
                aw_seconds = float(aw_sites.get(site, 0) or 0)
                extension_seconds = float(extension_sites.get(site, 0) or 0)
                delta = extension_seconds - aw_seconds
                if abs(delta) >= 15:
                    site_differences.append(
                        (abs(delta), site, aw_seconds, extension_seconds, delta))
            site_differences.sort(reverse=True)
            if site_differences:
                lines.append('  Empresas diferenças por domínio:')
                for _, site, aw_seconds, extension_seconds, delta in site_differences[:10]:
                    lines.append(
                        f"    {site}: ActivityWatch {format_report_time(aw_seconds)} | "
                        f"Extensão {format_report_time(extension_seconds)} | "
                        f"{delta / 60:+.1f}min")
            else:
                lines.append('  Sem diferenças relevantes por domínio nesta amostra.')
    return '\n'.join(lines)


def show_comparison():
    store = native.NativeStore(QUEUE_PATH, protect, unprotect)
    try:
        rows = store.comparisons()
    finally:
        store.close()
    report = build_comparison_report(rows)
    atomic_write(COMPARISON_REPORT_PATH, report.encode('utf-8'))
    print(report)
    print(f'\nRelatório salvo em: {COMPARISON_REPORT_PATH}')



def login_cli():
    """Direct email/password login, bypassing the browser extension.

    Use this when the extension isn't installed or approved on a given
    machine yet - it calls the same Supabase password grant the extension
    uses indirectly through /v1/pair, and stores the session the same way
    AgentSession.load() expects (DPAPI-protected, current Windows user only).
    The password is read with getpass so it is never echoed or logged.
    """
    print('Login GestHora (sem extensão) — e-mail e senha não são salvos.')
    email = input('E-mail: ').strip()
    if not email:
        raise core.SafeError('Informe o e-mail.')
    password = getpass.getpass('Senha: ')
    if not password:
        raise core.SafeError('Informe a senha.')
    AgentSession.login(email, password)
    print('Login realizado. A sincronização usará esta conta automaticamente.')


def browser_setup():
    token = browser.load_or_create_token(
        BROWSER_TOKEN_PATH, protect, unprotect)
    print('Extensão GestHora Browser — modo de comparação')
    if getattr(sys, 'frozen', False):
        print('Abra a extensão GestHora instalada pela loja.')
        print('Em condições normais, conecte usando a mesma conta.')
        print('Código de suporte para conexão manual:')
    else:
        print('1. Abra edge://extensions ou chrome://extensions')
        print('2. Ative o Modo do desenvolvedor')
        print('3. Clique em Carregar sem compactação')
        print(f'4. Selecione esta pasta: {BROWSER_EXTENSION_DIR}')
        print('5. Na tela da extensão, informe este código de conexão:')
    if getattr(sys, 'frozen', False):
        show_install_message('Código de conexão para suporte:\n\n' + token)
    else:
        print(token)
        print('Esses dados permanecem locais e ainda não alteram as horas oficiais.')


def show_install_message(message, error=False):
    if os.name == 'nt' and getattr(sys, 'frozen', False):
        icon = 0x10 if error else 0x40
        ctypes.windll.user32.MessageBoxW(None, message, 'GestHora', icon)
    else:
        print(message)


def confirm_install():
    if os.name != 'nt' or not getattr(sys, 'frozen', False):
        return True
    answer = ctypes.windll.user32.MessageBoxW(
        None,
        'Instalar o GestHora neste computador?\n\n'
        'O agente acompanhará aplicativos e tempo ativo para você revisar '
        'suas horas. Entre no site GestHora para vincular sua conta.',
        'Instalar GestHora', 0x24)
    return answer == 6


def main():
    parser = argparse.ArgumentParser(description='GestHora Agent para Windows')
    parser.add_argument('action', nargs='?', default='install', choices=('install', 'run', 'supervise', 'status', 'compare', 'browser-setup', 'login', 'uninstall'))
    args = parser.parse_args()
    if args.action == 'install':
        if confirm_install():
            install()
            show_install_message(
                'Instalação concluída.\n\n'
                'Entre no site GestHora e clique em Conectar este computador. A extensão é opcional para registrar abas.')
    elif args.action == 'run':
        run_agent()
    elif args.action == 'supervise':
        run_supervisor()
    elif args.action == 'status':
        show_status()
    elif args.action == 'compare':
        show_comparison()
    elif args.action == 'browser-setup':
        browser_setup()
    elif args.action == 'login':
        login_cli()
    else:
        uninstall()


if __name__ == '__main__':
    try:
        main()
    except KeyboardInterrupt:
        safe_status('stopped', 'Encerrado pelo usuário')
    except core.SafeError as exc:
        if sys.argv[1:2] in (['run'], ['supervise']):
            safe_status('pending', str(exc))
            log(f'Pendente: {exc}')
        else:
            show_install_message(f'Não foi possível concluir: {exc}', error=True)
        sys.exit(1)
    except Exception as exc:
        safe_status('error', 'Falha inesperada; consulte o diagnóstico.')
        log(f'Falha inesperada: {type(exc).__name__}')
        if sys.argv[1:2] not in (['run'], ['supervise']):
            show_install_message(
                f'Não foi possível concluir. Consulte o diagnóstico em {LOG_PATH}.',
                error=True)
        sys.exit(1)
