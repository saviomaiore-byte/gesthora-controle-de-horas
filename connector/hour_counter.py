"""GestHora pilot. Python 3.10+, standard library only; no keylogging or screenshots."""
import argparse
import collections
import datetime as dt
import getpass
import hashlib
import json
import math
import os
import re
from pathlib import Path
import socket
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid

UTC = dt.timezone.utc
AW = 'http://127.0.0.1:5600'
SUPABASE = 'https://SEU-PROJETO.supabase.co'
PUBLIC_KEY = 'sb_publishable_SUA_CHAVE'
PACTUM = '96a64faf-0817-462f-80ec-ca9919288df0'
APP_NAMES = {'msedge.exe': 'Edge', 'chrome.exe': 'Chrome', 'firefox.exe': 'Firefox',
             'chatgpt.exe': 'ChatGPT', 'claude.exe': 'Claude', 'cursor.exe': 'Cursor',
             'excel.exe': 'Excel', 'winword.exe': 'Word', 'powerpnt.exe': 'PowerPoint',
             'acrobat.exe': 'Acrobat', 'acrord32.exe': 'PDF', 'code.exe': 'Visual Studio Code'}
DOCUMENT_APPS = {'excel.exe', 'winword.exe', 'powerpnt.exe', 'acrobat.exe', 'acrord32.exe'}
IDE_APPS = {'code.exe', 'cursor.exe'}
BROWSER_NAMES = {'Edge': 'edge', 'Chrome': 'chrome', 'Firefox': 'firefox'}
SYNC_NOTICE = (
    'Envio habilitado: duração ativa, aplicativo, domínio e título da aba quando disponível, '
    'além do projeto sugerido, assunto de commits e nomes de arquivos alterados, e se houve '
    'uso recente do mouse ou teclado em cada tela (nunca quais teclas). '
    'Caminho da URL ativa também é enviado, sem parâmetros/fragmentos.',
    'URL completa (com parâmetros e fragmentos), texto digitado, teclas, capturas de tela ou '
    'conteúdo da página não são enviados. Senha e sessão não são salvas.',
)


NOISE_APPS = {
    'applicationframehost.exe', 'chatgptinstaller.exe', 'searchhost.exe',
    'startmenuexperiencehost.exe', 'shellhost.exe', 'shellexperiencehost.exe',
    'pickerhost.exe', 'openwith.exe', 'unknown',
}
SEARCH_HOSTS = {
    'bing.com', 'www.bing.com', 'google.com', 'www.google.com',
    'duckduckgo.com', 'search.yahoo.com',
}


def canonical_context_key(key, label):
    if key == 'site:localhost' and re.search(r'(?:hour[ -]?counter|gesthora)', label, re.I):
        return 'project:hour-counter'
    if key == 'site:preview--logistica-pactum.lovable.app':
        return 'project:pactum'
    aliases = {
        'site:claude.ai': 'app:claude.exe',
        'site:cursor.com': 'app:cursor.exe',
        'site:chatgpt.com': 'app:chatgpt.exe',
        'site:openai.com': 'app:chatgpt.exe',
    }
    return aliases.get(key, key)


def ignored_context(key, label):
    if key.startswith('app:'):
        process = key[4:]
        return process in NOISE_APPS or bool(re.search(r'setup.*\.tmp$', process))
    if key.startswith('site:'):
        return (key[5:] in SEARCH_HOSTS
                or bool(re.search(r'\b(?:pesquisar|login)\b', label, re.I)))
    return False


class SafeError(Exception):
    pass


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        raise SafeError('Redirecionamento inesperado: conexão interrompida.')


def _safe_error_reason(exc):
    """Motivo de uma recusa da API, sem dados do usuário.

    Só a mensagem de P0001 (raise exception das nossas funções, textos fixos
    como "Coleta expirada") é exibida; para os demais erros, só o código
    SQLSTATE, porque message/details podem conter valores da atividade.
    """
    try:
        payload = json.loads(exc.read(4096).decode('utf-8'))
        code = str(payload.get('code') or '')
        if not re.fullmatch(r'[A-Z0-9]{5}', code):
            return ''
        message = str(payload.get('message') or '')
        if code == 'P0001' and 0 < len(message) <= 120 and '\n' not in message:
            return f' ({code}: {message})'
        return f' ({code})'
    except Exception:
        return ''


def request(url, body=None, headers=None):
    data = None if body is None else json.dumps(body).encode('utf-8')
    req = urllib.request.Request(url, data=data, headers={'Content-Type': 'application/json', **(headers or {})})
    # Loopback must never pass through a corporate proxy. Remote HTTPS keeps system proxy support.
    handlers = [NoRedirect()]
    if url.startswith(AW + '/'):
        handlers.append(urllib.request.ProxyHandler({}))
    try:
        with urllib.request.build_opener(*handlers).open(req, timeout=30) as response:
            return json.load(response)
    except urllib.error.HTTPError as exc:
        # Do not echo server payloads, tokens, URL parameters or user activity.
        reason = _safe_error_reason(exc)
        raise SafeError(f'Falha HTTP {exc.code}{reason}. Confira login, perfil ativo e conexão. Nenhum lote parcial é salvo.') from None
    except (urllib.error.URLError, TimeoutError, OSError, ValueError):
        raise SafeError('Não foi possível ler a resposta. Confira ActivityWatch, internet e horário do Windows.') from None


def timestamp(value):
    parsed = dt.datetime.fromisoformat(value.replace('Z', '+00:00'))
    if parsed.tzinfo is None:
        raise ValueError('Timestamp sem fuso')
    return parsed.timestamp()


def iso(seconds):
    return dt.datetime.fromtimestamp(seconds, UTC).isoformat().replace('+00:00', 'Z')


def classify(url):
    # Exact hosts and stable IDs only; generic titles are not evidence of work on a project.
    try:
        parsed = urllib.parse.urlsplit(url)
        if parsed.scheme not in ('http', 'https'):
            return 'A classificar'
        if parsed.hostname == 'lovable.dev' and parsed.path.rstrip('/') == '/projects/' + PACTUM:
            return 'Pactum Logista Hub'
        if parsed.hostname == 'app.exemplo.com.br':
            return 'GestHora'
    except ValueError:
        pass
    return 'A classificar'


def site_host(url):
    """Return only a web host, never a path, query, title or full URL."""
    try:
        parsed = urllib.parse.urlsplit(url)
        if parsed.scheme in ('http', 'https') and parsed.hostname:
            host = parsed.hostname.lower().rstrip('.')
            if len(host) <= 140 and re.fullmatch(r'[a-z0-9.:-]+', host):
                return host
    except ValueError:
        pass
    return None


def app_name(process):
    name = process.replace('\\', '/').rsplit('/', 1)[-1].lower()
    if name in APP_NAMES:
        return APP_NAMES[name]
    safe = re.sub(r'[^a-z0-9._-]', '', name)[:80]
    return safe or 'Outros'


def normalize_title(raw_title):
    title = re.sub(r'\s+', ' ', str(raw_title)).strip()
    # ActivityWatch sometimes reports a URL-like title; remove query/hash data.
    title = title.split('?', 1)[0].split('#', 1)[0].strip()
    return title[:160]


AI_PROVIDERS = {
    'chatgpt.com': ('gpt', 'GPT'),
    'www.chatgpt.com': ('gpt', 'GPT'),
    'claude.ai': ('claude', 'Claude'),
    'www.claude.ai': ('claude', 'Claude'),
}


def ai_conversation_context(url, title, app=None, conv_id=None):
    """Create a stable, privacy-safe context for one AI conversation.

    conv_id is an opaque identifier already hashed by the caller (e.g. the
    browser extension, which sees the full URL but never sends it). It is
    used only when the URL itself carries no conversation id, so two
    conversations sharing an identical or generic title still separate.
    """
    provider = None
    conversation_id = ''
    if url:
        try:
            parsed = urllib.parse.urlsplit(url)
            provider = AI_PROVIDERS.get((parsed.hostname or '').lower())
            parts = [part for part in parsed.path.split('/') if part]
            if provider and len(parts) >= 2 and parts[0].lower() in ('c', 'chat'):
                conversation_id = parts[1]
        except ValueError:
            pass
    if provider is None and app in ('ChatGPT', 'Claude'):
        provider = ('gpt', 'GPT') if app == 'ChatGPT' else ('claude', 'Claude')
    if provider is None:
        return None
    clean = re.sub(r'^\(\d+\)\s*', '', normalize_title(title))
    clean = re.sub(r'\s*[-–—|]\s*(?:ChatGPT|Claude)\s*$', '', clean, flags=re.I).strip()
    if clean.casefold() in {'', 'chatgpt', 'claude', 'new chat', 'nova conversa'}:
        clean = ''
    identity = conversation_id or conv_id or clean.casefold()
    if not identity or not clean:
        return None
    digest = hashlib.sha256((provider[0] + ':' + identity).encode('utf-8')).hexdigest()[:20]
    label = f'{clean[:145]} - {provider[1]}'
    process_name = 'chatgpt' if provider[0] == 'gpt' else 'claude'
    return f'app:{process_name}.exe:{digest}', label[:160]


def document_context(process, title):
    """Create a stable context for one open document (sheet, doc, slide deck, PDF)."""
    key_process = process.replace('\\', '/').rsplit('/', 1)[-1].lower()
    if key_process not in DOCUMENT_APPS:
        return None
    app_label = app_name(key_process)
    clean = re.sub(r'^[•●*]\s*', '', normalize_title(title))
    clean = re.sub(r'\s*[-–—]\s*' + re.escape(app_label) + r'\s*$', '', clean, flags=re.I).strip()
    if clean.casefold() in {'', app_label.casefold()}:
        return None
    digest = hashlib.sha256((key_process + ':' + clean.casefold()).encode('utf-8')).hexdigest()[:20]
    label = f'{clean[:145]} - {app_label}'
    return f'app:{key_process}:{digest}', label[:160]


def workspace_context(process, title):
    """Create a stable context for one open folder/workspace in an IDE."""
    key_process = process.replace('\\', '/').rsplit('/', 1)[-1].lower()
    if key_process not in IDE_APPS:
        return None
    app_label = app_name(key_process)
    clean = re.sub(r'^[•●*]\s*', '', normalize_title(title))
    clean = re.sub(r'\s*[-–—]\s*' + re.escape(app_label) + r'\s*$', '', clean, flags=re.I).strip()
    parts = [part.strip() for part in re.split(r'\s[-–—]\s', clean) if part.strip()]
    if len(parts) < 2:
        return None
    workspace = parts[-1]
    if workspace.casefold() in {'', app_label.casefold()}:
        return None
    digest = hashlib.sha256((key_process + ':' + workspace.casefold()).encode('utf-8')).hexdigest()[:20]
    label = f'{workspace[:145]} - {app_label}'
    return f'app:{key_process}:{digest}', label[:160]


def desktop_context(process, title, app_label):
    """Try, in order, an AI conversation, a document or an IDE workspace context."""
    context = ai_conversation_context('', title, app_label)
    if context:
        return context
    context = document_context(process, title)
    if context:
        return context
    return workspace_context(process, title)


def summarize(windows, afk, browsers, start, end, diagnostics=None):
    """Count foreground, not-AFK seconds by app or browser host.

    A minute may contain several contexts, but their durations never overlap.
    Only normalized app names and hostnames leave this function.
    """
    edges = collections.defaultdict(list)
    def add(kind, events):
        for index, event in enumerate(events):
            try:
                a = timestamp(event['timestamp'])
                duration = float(event['duration'])
                if not math.isfinite(duration) or duration <= 0:
                    continue
                b = min(end, a + duration)
                a = max(start, a)
                if b <= a:
                    continue
                key = (kind, index)
                edges[a].append((key, event.get('data', {})))
                edges[b].append((key, None))
            except (ValueError, TypeError, KeyError):
                raise SafeError('Evento local inválido; sincronização cancelada para evitar contagem incorreta.') from None
    add('window', windows)
    add('afk', afk)
    for name, events in browsers.items():
        add(name, events)
    active = collections.defaultdict(dict)
    minutes = {}
    counters = collections.Counter()
    points = sorted(edges)
    for pos, a in enumerate(points[:-1]):
        for (kind, index), data in edges[a]:
            if data is None:
                active[kind].pop(index, None)
            else:
                active[kind][index] = data
        b = points[pos + 1]
        if not active['afk'] or any(x.get('status') != 'not-afk' for x in active['afk'].values()):
            if any(classify(str(x.get('url', ''))) == 'Pactum Logista Hub'
                   for name in BROWSER_NAMES.values() for x in active[name].values()):
                counters['Pactum sem presença ativa comprovada (s)'] += b - a
            continue
        if len(active['window']) != 1:
            counters['Presença ativa sem janela única (s)'] += b - a
            continue
        window = next(iter(active['window'].values()))
        process = str(window.get('app', '')).lower()
        if not process or process in ('lockapp.exe', 'logonui.exe', 'screensaverengine'):
            continue
        app = app_name(process)
        browser = BROWSER_NAMES.get(app)
        project = 'A classificar'
        context_key = 'app:' + re.sub(r'[^a-z0-9._-]', '', process.replace('\\', '/').rsplit('/', 1)[-1])[:80]
        context_label = app
        desktop = desktop_context(process, window.get('title', ''), app)
        if desktop:
            context_key, context_label = desktop
        if browser and len(active[browser]) == 1:
            tab = next(iter(active[browser].values()))
            if tab.get('incognito'):
                continue
            url = str(tab.get('url', ''))
            host = site_host(url)
            if host:
                project = classify(url)
                raw_title = str(tab.get('title', '')).strip()
                title = normalize_title(raw_title)
                # AI conversations get one stable context without sending their URL or conversation ID.
                ai_context = ai_conversation_context(url, title)
                if ai_context:
                    context_key, context_label = ai_context
                # Stable project names remain consolidated; other sites use the tab title.
                elif project == 'Pactum Logista Hub':
                    context_key = 'project:pactum'
                    context_label = title or project
                elif project == 'GestHora':
                    context_key = 'project:hour-counter'
                    context_label = title or project
                elif title:
                    context_key = 'site:' + host
                    context_label = title
                else:
                    context_key = 'site:' + host
                    context_label = host
            counters['Navegador com aba correspondente (s)'] += b - a
        elif browser:
            counters['Navegador sem aba única correspondente (s)'] += b - a
        counters[f'Atividade em {app} (s)'] += b - a
        if project == 'Pactum Logista Hub':
            counters['Pactum reconhecido antes de agrupar (s)'] += b - a
        if ignored_context(context_key, context_label):
            continue
        context_key = canonical_context_key(context_key, context_label)
        while a < b:
            minute = math.floor(a / 60) * 60
            stop = min(b, minute + 60)
            entry = minutes.setdefault((minute, context_key), {
                'seconds': 0.0, 'project': project, 'label': context_label, 'apps': set()})
            entry['seconds'] += stop - a
            entry['apps'].add(app)
            a = stop
    rows = []
    contexts_by_minute = collections.defaultdict(set)
    for (minute, context_key), entry in sorted(minutes.items()):
        seconds = math.floor(min(60, entry['seconds']) * 1000) / 1000
        if seconds <= 0:
            continue
        project = entry['project']
        rows.append({'minute_start': iso(minute), 'context_key': context_key,
                     'context_label': entry['label'], 'active_seconds': seconds,
                     'project_hint': project,
                     'app': next(iter(entry['apps'])) if len(entry['apps']) == 1 else 'Vários',
                     'classification': 'a_classificar' if project == 'A classificar' else 'vinculo_conhecido'})
        contexts_by_minute[minute].add(context_key)
    if diagnostics is not None:
        diagnostics.update({key: round(value, 3) for key, value in sorted(counters.items())})
        diagnostics['Pactum após agrupar (s)'] = round(sum(
            row['active_seconds'] for row in rows if row['project_hint'] == 'Pactum Logista Hub'), 3)
        diagnostics['Minutos com Pactum e outro contexto'] = sum(
            1 for keys in contexts_by_minute.values() if 'project:pactum' in keys and len(keys) > 1)
    return rows


def collect(day, hostname, diagnose=False):
    captured = dt.datetime.now(UTC)
    local_tz = dt.datetime.now().astimezone().tzinfo
    start = dt.datetime.combine(day, dt.time(), local_tz).timestamp()
    end = min(dt.datetime.combine(day + dt.timedelta(days=1), dt.time(), local_tz).timestamp(), captured.timestamp() - 10)
    buckets = request(AW + '/api/0/buckets/')
    selected = {bid: meta for bid, meta in buckets.items()
                if str(meta.get('hostname', '')).casefold() == hostname.casefold()}
    def choose(prefix, required=False):
        matches = [bid for bid in selected if bid.startswith(prefix + '_')]
        if len(matches) > 1 or (required and not matches):
            raise SafeError('Coletores ausentes ou duplicados para este computador. Confira Raw Data.')
        return matches[0] if matches else None
    def events(bid):
        if not bid:
            return []
        # Include earlier events spanning midnight. Missing coverage stays uncounted.
        params = urllib.parse.urlencode({'start': iso(start - 86400), 'end': iso(end), 'limit': 100000})
        result = request(AW + '/api/0/buckets/' + urllib.parse.quote(bid, safe='') + '/events?' + params)
        if not isinstance(result, list) or len(result) >= 100000:
            raise SafeError('Volume de eventos inesperado; lote não enviado.')
        return result
    windows = events(choose('aw-watcher-window', True))
    afk = events(choose('aw-watcher-afk', True))
    if not windows or not afk:
        raise SafeError('Não há eventos de janela e presença suficientes nesse dia; lote não enviado.')
    browsers = {name: events(choose('aw-watcher-web-' + name)) for name in BROWSER_NAMES.values()}
    diagnostics = {} if diagnose else None
    rows = summarize(windows, afk, browsers, start, end, diagnostics)
    if diagnose:
        print('\nDIAGNÓSTICO LOCAL v0.1.1 — somente contagens, sem títulos ou URLs')
        print('Período UTC:', iso(start), 'até', iso(end))
        print('Computador encontrado:', bool(selected))
        def inside(event):
            return (timestamp(event['timestamp']) < end
                    and timestamp(event['timestamp']) + float(event['duration']) > start)
        print('Eventos de janela no período:', sum(inside(e) for e in windows))
        print('Eventos de presença no período:', sum(inside(e) for e in afk))
        for name, stream in browsers.items():
            current = [e for e in stream if inside(e)]
            pactum = [e for e in current if classify(str(e.get('data', {}).get('url', ''))) == 'Pactum Logista Hub']
            print(f'Coletor {name}: encontrado={choose("aw-watcher-web-" + name) is not None}; '
                  f'eventos={len(current)}; eventos Pactum={len(pactum)}')
        for key, value in diagnostics.items():
            print(f'{key}: {value}')
        print('FIM DO DIAGNÓSTICO — nada enviado\n')
    return rows, captured.isoformat()


def device_id():
    root = Path(os.environ.get('LOCALAPPDATA', str(Path.home()))) / 'HourCounterUnified'
    root.mkdir(parents=True, exist_ok=True)
    path = root / 'device-id.txt'
    try:
        with path.open('x', encoding='utf-8') as file:
            file.write(str(uuid.uuid4()))
    except FileExistsError:
        pass
    try:
        return str(uuid.UUID(path.read_text(encoding='utf-8').strip()))
    except ValueError:
        raise SafeError('Identificador local inválido; não apague nem substitua sem suporte.') from None


class Session:
    def __init__(self, email, password):
        self.headers = {'apikey': PUBLIC_KEY}
        self.set_session(request(SUPABASE + '/auth/v1/token?grant_type=password',
                                 {'email': email, 'password': password}, self.headers))

    def set_session(self, data):
        if not data.get('access_token') or not data.get('refresh_token'):
            raise SafeError('Login sem sessão utilizável. Se houver MFA, este piloto ainda não oferece esse fluxo.')
        self.access = data['access_token']
        self.refresh = data['refresh_token']
        self.expires = time.time() + data.get('expires_in', 3600) - 90

    def sync(self, device, day, captured, rows):
        if time.time() >= self.expires:
            self.set_session(request(SUPABASE + '/auth/v1/token?grant_type=refresh_token',
                                     {'refresh_token': self.refresh}, self.headers))
        return request(SUPABASE + '/rest/v1/rpc/ingest_activity_day',
                       {'p_device': device, 'p_day': day.isoformat(), 'p_captured_at': captured, 'p_rows': rows},
                       {**self.headers, 'Authorization': 'Bearer ' + self.access})


    def sync_segments_v2(self, device, captured, segments):
        if time.time() >= self.expires:
            self.set_session(request(SUPABASE + '/auth/v1/token?grant_type=refresh_token',
                                     {'refresh_token': self.refresh}, self.headers))
        return request(SUPABASE + '/rest/v1/rpc/ingest_activity_segments_v2',
                       {'p_device': device, 'p_captured_at': captured, 'p_segments': segments},
                       {**self.headers, 'Authorization': 'Bearer ' + self.access})

    def close_completed_months(self):
        if time.time() >= self.expires:
            self.set_session(request(SUPABASE + '/auth/v1/token?grant_type=refresh_token',
                                     {'refresh_token': self.refresh}, self.headers))
        return request(SUPABASE + '/rest/v1/rpc/close_completed_activity_months', {},
                       {**self.headers, 'Authorization': 'Bearer ' + self.access})


def show(rows, day):
    totals = collections.Counter()
    for row in rows:
        totals[row['context_label']] += row['active_seconds']
    print(f'\nEmpresa | {day} (dia local) | {len({row["minute_start"] for row in rows})} minutos com atividade detectada')
    for project, seconds in sorted(totals.items()):
        print(f'  {project}: {int(seconds // 60)} min {int(seconds % 60)} s')
    print('Sugestões, não horas aprovadas. Sem interação não significa improdutividade.')


def main():
    parser = argparse.ArgumentParser(description='GestHora — piloto ActivityWatch')
    parser.add_argument('--sync', action='store_true', help='Enviar sugestões com seu login (padrão: somente prévia local)')
    parser.add_argument('--watch', action='store_true', help='Repetir a cada 60 segundos até Ctrl+C')
    parser.add_argument('--diagnose', action='store_true', help='Diagnóstico local com contagens, sem envio')
    parser.add_argument('--day', type=dt.date.fromisoformat, help='Dia local YYYY-MM-DD, últimos 7 dias')
    parser.add_argument('--hostname', default=socket.gethostname(), help='Hostname exato exibido no ActivityWatch')
    args = parser.parse_args()
    if args.diagnose and (args.sync or args.watch):
        parser.error('--diagnose não pode ser combinado com --sync ou --watch')
    print('GestHora — piloto visível. Ctrl+C ou fechar esta janela interrompe o conector.')
    print('Prévia local.' if not args.sync else 'Envio habilitado: duração, aplicativo, domínio da aba e projeto sugerido.')
    print('O título da aba e o caminho da página podem ser enviados, sem parâmetros/fragmentos; teclas e capturas de tela não são enviadas. Senha e sessão não são salvas.')
    session = None
    device = None
    # Validate local collection before requesting login or creating the device identifier.
    initial_day = args.day or dt.datetime.now().astimezone().date()
    rows, captured = collect(initial_day, args.hostname, diagnose=args.diagnose)
    show(rows, initial_day)
    if args.sync:
        email = input('E-mail do GestHora: ').strip()
        password = getpass.getpass('Senha (não aparece ao digitar): ')
        session = Session(email, password)
        del password
        device = device_id()
        print(f'{session.sync(device, initial_day, captured, rows)} sugestões sincronizadas.')
    if not args.watch:
        return
    while True:
        time.sleep(60)
        # Re-read yesterday too to recover a brief outage or UTC midnight rollover.
        today = dt.datetime.now().astimezone().date()
        days = [args.day] if args.day else [today - dt.timedelta(days=1), today]
        for day in days:
            try:
                rows, captured = collect(day, args.hostname)
                show(rows, day)
                if session:
                    print(f'{session.sync(device, day, captured, rows)} sugestões sincronizadas.')
            except SafeError as exc:
                print(f'Pendente para {day}: {exc} Nova tentativa no próximo ciclo.')


if __name__ == '__main__':
    try:
        main()
    except KeyboardInterrupt:
        print('\nConector encerrado. O ActivityWatch continua independente.')
    except SafeError as exc:
        print(f'Não concluído: {exc}')
        sys.exit(1)


