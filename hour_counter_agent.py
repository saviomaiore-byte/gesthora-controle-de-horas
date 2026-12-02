"""GestHora background agent for Windows.

Stores only the Supabase session encrypted with Windows DPAPI. Passwords and complete URLs are never stored. Window titles collected in
comparison mode are written only as DPAPI-encrypted SQLite values.
"""
import argparse
import ctypes
from ctypes import wintypes
import datetime as dt
import getpass
import json
import os
import shutil
import sqlite3
from pathlib import Path
import socket
import subprocess
import sys
import time

import browser_collector as browser
import hour_counter as core
import native_collector as native


TASK_NAME = 'HourCounterAgent'
INTERVAL_SECONDS = 300
STATE_DIR = Path(os.environ.get('LOCALAPPDATA', str(Path.home()))) / 'HourCounterPilot'
SESSION_PATH = STATE_DIR / 'session.bin'
STATUS_PATH = STATE_DIR / 'agent-status.json'
LOG_PATH = STATE_DIR / 'agent.log'
COMPARISON_REPORT_PATH = STATE_DIR / 'collector-comparison.txt'
APP_DIR = STATE_DIR / 'app'
PID_PATH = STATE_DIR / 'agent.pid'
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

    def set_session(self, data):
        super().set_session(data)
        payload = json.dumps({
            'access_token': self.access,
            'refresh_token': self.refresh,
            'expires_at': self.expires,
        }, separators=(',', ':')).encode('utf-8')
        atomic_write(SESSION_PATH, protect(payload))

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
        for day_text, device, captured, encrypted in batches:
            try:
                rows = json.loads(unprotect(encrypted).decode('utf-8'))
                synchronized += int(session.sync(
                    device, dt.date.fromisoformat(day_text), captured, rows))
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


def sync_days(session, hostname):
    today = dt.datetime.now().astimezone().date()
    device = core.device_id()
    collected = 0
    pending = []
    queue = OfflineQueue()
    comparison_store = native.NativeStore(QUEUE_PATH, protect, unprotect)
    browser_store = browser.BrowserStore(QUEUE_PATH, protect)
    latest_comparison = None
    try:
        for day in (today - dt.timedelta(days=1), today):
            try:
                rows, captured = core.collect(day, hostname)
                latest_comparison = comparison_store.compare(
                    day, rows, browser_store.summary(day))
                queue.enqueue(device, day, captured, rows)
                collected += 1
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
    finally:
        comparison_store.close()
        queue.close()


def run_agent():
    atomic_write(PID_PATH, str(os.getpid()).encode('ascii'))
    hostname = socket.gethostname()
    safe_status('starting', 'Iniciando coletores')
    log('Agente iniciado com coletor nativo em modo de comparação.')
    collector = native.NativeStore(QUEUE_PATH, protect, unprotect)
    browser_store = browser.BrowserStore(QUEUE_PATH, protect)
    browser_token = browser.load_or_create_token(
        BROWSER_TOKEN_PATH, protect, unprotect)
    browser_server = browser.start_server(browser_store, browser_token)
    log('Receptor local do navegador iniciado em 127.0.0.1.')
    next_sync = 0.0
    try:
        while True:
            try:
                collector.record(native.observe())
            except Exception as exc:
                log(f'Coletor nativo pendente: {type(exc).__name__}')
            now = time.monotonic()
            if now >= next_sync:
                try:
                    sync_days(AgentSession.load(), hostname)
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
        collector.close()


def pythonw_path():
    executable = Path(sys.executable)
    candidate = executable.with_name('pythonw.exe')
    return candidate if candidate.exists() else executable


def task_command(script_path=None):
    script = Path(script_path or __file__).resolve()
    return f'"{pythonw_path()}" "{script}" run'


def stop_running_agent():
    if not PID_PATH.exists():
        return
    try:
        pid = int(PID_PATH.read_text(encoding='ascii').strip())
        if pid != os.getpid():
            subprocess.run(['taskkill', '/PID', str(pid), '/F'],
                           capture_output=True, text=True)
    except (OSError, ValueError):
        pass
    PID_PATH.unlink(missing_ok=True)


def install():
    print('Ativação automática do GestHora')
    reuse = False
    if SESSION_PATH.exists():
        try:
            AgentSession.load()
            reuse = True
            print('Sessão protegida existente será reutilizada.')
        except core.SafeError:
            reuse = False
    if not reuse:
        email = input('E-mail do GestHora: ').strip()
        password = getpass.getpass('Senha (não aparece ao digitar): ')
        try:
            AgentSession.login(email, password)
        finally:
            del password
    stop_running_agent()
    APP_DIR.mkdir(parents=True, exist_ok=True)
    source_agent = Path(__file__).resolve()
    source_core = source_agent.with_name('hour_counter.py')
    source_native = source_agent.with_name('native_collector.py')
    source_browser = source_agent.with_name('browser_collector.py')
    source_extension = source_agent.with_name('browser-extension')
    if (not source_core.exists() or not source_native.exists()
            or not source_browser.exists() or not source_extension.exists()):
        raise core.SafeError('Arquivos do agente não foram encontrados ao lado do instalador.')
    installed_agent = APP_DIR / 'hour_counter_agent.py'
    installed_core = APP_DIR / 'hour_counter.py'
    installed_native = APP_DIR / 'native_collector.py'
    installed_browser = APP_DIR / 'browser_collector.py'
    if source_agent.resolve() != installed_agent.resolve():
        shutil.copy2(source_agent, installed_agent)
    if source_core.resolve() != installed_core.resolve():
        shutil.copy2(source_core, installed_core)
    if source_native.resolve() != installed_native.resolve():
        shutil.copy2(source_native, installed_native)
    if source_browser.resolve() != installed_browser.resolve():
        shutil.copy2(source_browser, installed_browser)
    if source_extension.resolve() != BROWSER_EXTENSION_DIR.resolve():
        shutil.copytree(source_extension, BROWSER_EXTENSION_DIR, dirs_exist_ok=True)
    STARTUP_PATH.parent.mkdir(parents=True, exist_ok=True)
    launch = f'"{pythonw_path()}" "{installed_agent}" run'
    escaped = launch.replace('"', '""')
    STARTUP_PATH.write_text(
        'Set shell = CreateObject("WScript.Shell")\n'
        f'shell.Run "{escaped}", 0, False\n', encoding='utf-8')
    creationflags = getattr(subprocess, 'CREATE_NO_WINDOW', 0) | getattr(subprocess, 'DETACHED_PROCESS', 0)
    subprocess.Popen([str(pythonw_path()), str(installed_agent), 'run'],
                     creationflags=creationflags, close_fds=True)
    safe_status('starting', 'Agente registrado na inicialização do Windows')
    print('Agente ativado. Ele sincronizará automaticamente a cada 5 minutos.')


def uninstall():
    if STARTUP_PATH.exists():
        STARTUP_PATH.unlink()
    stop_running_agent()
    if SESSION_PATH.exists():
        SESSION_PATH.unlink()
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



def browser_setup():
    token = browser.load_or_create_token(
        BROWSER_TOKEN_PATH, protect, unprotect)
    print('Extensão GestHora Browser — modo de comparação')
    print('1. Abra edge://extensions ou chrome://extensions')
    print('2. Ative o Modo do desenvolvedor')
    print('3. Clique em Carregar sem compactação')
    print(f'4. Selecione esta pasta: {BROWSER_EXTENSION_DIR}')
    print('5. Na tela da extensão, informe este código de conexão:')
    print(token)
    print('Esses dados permanecem locais e ainda não alteram as horas oficiais.')


def main():
    parser = argparse.ArgumentParser(description='GestHora Agent para Windows')
    parser.add_argument('action', choices=('install', 'run', 'status', 'compare', 'browser-setup', 'uninstall'))
    args = parser.parse_args()
    if args.action == 'install':
        install()
    elif args.action == 'run':
        run_agent()
    elif args.action == 'status':
        show_status()
    elif args.action == 'compare':
        show_comparison()
    elif args.action == 'browser-setup':
        browser_setup()
    else:
        uninstall()


if __name__ == '__main__':
    try:
        main()
    except KeyboardInterrupt:
        safe_status('stopped', 'Encerrado pelo usuário')
    except core.SafeError as exc:
        print(f'Não concluído: {exc}')
        sys.exit(1)
