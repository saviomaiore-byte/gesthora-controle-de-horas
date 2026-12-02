"""Build official minute rows from GestHora native and browser collectors."""
import collections
import datetime as dt
import json
import math
import re
import sqlite3

from collection_coverage import summarize_day

BROWSERS = {'edge': 'edge', 'msedge': 'edge', 'chrome': 'chrome', 'google-chrome': 'chrome'}
MAX_BROWSER_SECONDS = 45.0
KOMUNIC_HOST = 'app.komunic.net'
KOMUNIC_BARE = 'https://app.komunic.net/newchat'
KOMUNIC_CHAT = re.compile(r'https://app\.komunic\.net/newchat/chat/\d+')
PAIR_SECONDS = 0.05


def _decode(value, unprotect):
    if not value:
        return ''
    try:
        return unprotect(value).decode('utf-8')
    except (UnicodeDecodeError, ValueError, OSError):
        return ''


def _context(core, process, title, host='', conv_id=''):
    label = core.app_name(process)
    project = 'A classificar'
    key = 'app:' + re.sub(r'[^a-z0-9._-]', '', process.lower().replace('\\\\', '/').rsplit('/', 1)[-1])[:80]
    context_label = label
    if host:
        url = 'https://' + host
        project = core.classify(url)
        clean_title = core.normalize_title(title)
        ai = core.ai_conversation_context(url, clean_title, conv_id=conv_id or None)
        if ai:
            key, context_label = ai
        elif project == 'Pactum Logista Hub':
            key, context_label = 'project:pactum', clean_title or project
        elif project == 'GestHora':
            key, context_label = 'project:hour-counter', clean_title or project
        else:
            key, context_label = 'site:' + host, clean_title or host
    else:
        desktop = core.desktop_context(process, title, label)
        if desktop:
            key, context_label = desktop
    key = core.canonical_context_key(key, context_label)
    if core.ignored_context(key, context_label):
        return None
    return key, context_label[:160], project, label


def _prefer_komunic_chat(rows, unprotect):
    """Duas extensões na mesma aba mandam o mesmo chat com e sem o número.

    Só age quando a duplicidade está provada: o mesmo evento, na mesma aba e no
    mesmo instante, com os dois endereços. Aí descarta a versão sem número no
    par e entre duas com número; a tela de chat vazia continua contando.
    """
    tabs = collections.defaultdict(list)
    for position, (stamp, browser, host, _, _, encrypted_url, event, tab_id) in enumerate(rows):
        if str(host).lower() != KOMUNIC_HOST or tab_id is None:
            continue
        url = _decode(encrypted_url, unprotect)
        numbered = bool(KOMUNIC_CHAT.fullmatch(url))
        if not numbered and url != KOMUNIC_BARE:
            continue
        try:
            when = dt.datetime.fromisoformat(stamp).timestamp()
        except (TypeError, ValueError):
            continue
        tabs[(str(browser).lower(), tab_id)].append((when, position, numbered, event))
    dropped = set()
    for entries in tabs.values():
        numbered = [(when, event) for when, _, is_chat, event in entries if is_chat]
        bare = [entry for entry in entries if not entry[2]]
        paired = {position for when, position, _, event in bare
                  if any(event == other and abs(when - moment) <= PAIR_SECONDS for moment, other in numbered)}
        if not paired:
            continue
        # Quantos sem número no mesmo instante: dois significam tela vazia de verdade.
        empty = [when for when, position, _, _ in bare if position not in paired
                 and any(p != position and abs(when - w) <= PAIR_SECONDS for w, p, _, _ in bare)]
        for when, position, _, _ in bare:
            before = max((m for m, _ in numbered if m <= when), default=None)
            after = min((m for m, _ in numbered if m >= when), default=None)
            if position in paired:
                dropped.add(position)
            elif (before is not None and when - before <= MAX_BROWSER_SECONDS
                    and not any(before < e <= when for e in empty)
                    and after is not None and after - when <= MAX_BROWSER_SECONDS):
                dropped.add(position)
    return [row for position, row in enumerate(rows) if position not in dropped]


def iter_pieces(path, day, unprotect, core, captured=None, title_sink=None):
    """Devolve os trechos crus (start, end, active_seconds, contexto), sem agrupar.

    Mesmo costuramento de eventos que o collect() faz — uma chamada por fatia
    entre fronteiras de evento nativo/navegador — só que ainda não dobrado em
    linhas por minuto. A Tarefa 3 funde isto em episódios para o V2; o collect()
    continua agrupando por minuto para o V1, sem alteração de comportamento.
    """
    day_text = day.isoformat() if hasattr(day, 'isoformat') else str(day)
    now = dt.datetime.now().astimezone()
    captured = captured or dt.datetime.now(dt.timezone.utc).isoformat()
    db = sqlite3.connect(path, timeout=15)
    try:
        columns = {row[1] for row in db.execute('pragma table_info(native_events)')}
        media_column = 'media_data' if 'media_data' in columns else 'null as media_data'
        native_rows = db.execute('''
            select started_at,ended_at,app,title,active_seconds,state,'''+media_column+'''
            from native_events where day=? and state in ('active','passive') and active_seconds>0
            order by started_at,id
        ''', (day_text,)).fetchall()
        browser_columns = {row[1] for row in db.execute('pragma table_info(browser_events)')}
        tab_column = 'tab_id' if 'tab_id' in browser_columns else 'null as tab_id'
        browser_rows = db.execute('''
            select captured_at,browser,host,title,conv_id,source_url,event,'''+tab_column+'''
            from browser_events where day=? order by captured_at,id
        ''', (day_text,)).fetchall()
    finally:
        db.close()
    browser_rows = _prefer_komunic_chat(browser_rows, unprotect)
    browser_events = []
    for index, (stamp, browser, host, encrypted, conv_id, encrypted_url, *_) in enumerate(browser_rows):
        try:
            start = dt.datetime.fromisoformat(stamp)
        except (TypeError, ValueError):
            continue
        if index + 1 < len(browser_rows):
            try:
                following = dt.datetime.fromisoformat(browser_rows[index + 1][0])
            except (TypeError, ValueError):
                following = start + dt.timedelta(seconds=MAX_BROWSER_SECONDS)
        else:
            following = now
        end = min(following, start + dt.timedelta(seconds=MAX_BROWSER_SECONDS), now)
        if end > start:
            browser_events.append((start, end, str(browser).lower(), str(host).lower(),
                                    _decode(encrypted, unprotect), str(conv_id or ''),
                                    _decode(encrypted_url, unprotect)))
    pieces = []

    def add(start, end, seconds, context, source_url='', title=''):
        if not context or seconds <= 0 or end <= start:
            return
        key, label, project, app_label = context
        pieces.append((start, end, seconds, key, label, project, app_label, source_url))
        if title_sink:
            title_sink(start, end, seconds, key, label, app_label, source_url, title)

    for started_at, ended_at, process, encrypted_title, active_seconds, state, encrypted_media in native_rows:
        try:
            start = dt.datetime.fromisoformat(started_at)
            end = dt.datetime.fromisoformat(ended_at)
        except (TypeError, ValueError):
            continue
        duration = (end - start).total_seconds()
        active = min(float(active_seconds or 0), max(0.0, duration))
        if duration <= 0 or active <= 0:
            continue
        if state == 'passive':
            try:
                media = json.loads(unprotect(encrypted_media).decode('utf-8'))
            except (OSError, ValueError, UnicodeError, TypeError):
                continue
            browser = media.get('browser')
            if browser not in ('edge', 'chrome') or not media.get('host'):
                continue
            media_process = 'msedge.exe' if browser == 'edge' else 'chrome.exe'
            context = _context(core, media_process, media.get('title') or '',
                               media.get('host') or '')
            if context:
                key, label, project, app_label = context
                prefix = 'Reunião' if media.get('kind') == 'meeting' else 'Vídeo'
                add(start, end, active,
                    (key, f'{prefix} · {label}'[:160], project, app_label),
                    media.get('source_url') or '', media.get('title') or '')
            continue
        title = _decode(encrypted_title, unprotect)
        app_key = str(process).lower().removesuffix('.exe')
        browser_name = BROWSERS.get(app_key)
        if not browser_name:
            add(start, end, active, _context(core, str(process), title), title=title)
            continue
        boundaries = {start, end}
        candidates = []
        for item in browser_events:
            b_start, b_end, b_name, _, _, _, _ = item
            if b_name == browser_name and b_end > start and b_start < end:
                boundaries.add(max(start, b_start))
                boundaries.add(min(end, b_end))
                candidates.append(item)
        points = sorted(boundaries)
        factor = active / duration
        for left, right in zip(points, points[1:]):
            if right <= left:
                continue
            matching = [item for item in candidates if item[0] <= left and item[1] >= right]
            if matching:
                _, _, _, host, tab_title, conv_id, source_url = matching[-1]
                context = _context(core, str(process), tab_title, host, conv_id)
                shown_title = tab_title
            else:
                context = _context(core, str(process), title)
                source_url = ''
                shown_title = title
            add(left, right, (right - left).total_seconds() * factor, context, source_url, shown_title)
    coverage = summarize_day(path, day, now)['observed_seconds']
    return pieces, captured, coverage


def collect(path, day, unprotect, core, captured=None):
    """Return validated per-minute rows derived only from GestHora data."""
    pieces, captured, coverage = iter_pieces(path, day, unprotect, core, captured)
    minutes = collections.defaultdict(lambda: {'seconds': 0.0, 'project': '', 'label': '', 'apps': set()})
    for start, end, seconds, key, label, project, app_label, source_url in pieces:
        duration = (end - start).total_seconds()
        factor = min(1.0, seconds / duration) if duration else 0.0
        cursor = start
        while cursor < end:
            epoch = cursor.timestamp()
            minute_epoch = math.floor(epoch / 60) * 60
            minute_end = dt.datetime.fromtimestamp(minute_epoch + 60, cursor.tzinfo)
            stop = min(end, minute_end)
            entry = minutes[(minute_epoch, key, source_url)]
            entry['seconds'] += (stop - cursor).total_seconds() * factor
            entry['project'] = project
            entry['label'] = label
            entry['apps'].add(app_label)
            cursor = stop
    result = []
    totals = collections.defaultdict(float)
    for (minute_epoch, key, source_url), entry in sorted(minutes.items()):
        seconds = math.floor(min(60.0, entry['seconds']) * 1000) / 1000
        if seconds <= 0:
            continue
        totals[minute_epoch] += seconds
        result.append({
            'minute_start': core.iso(minute_epoch), 'context_key': key,
            'context_label': entry['label'], 'active_seconds': seconds,
            'project_hint': entry['project'],
            'app': next(iter(entry['apps'])) if len(entry['apps']) == 1 else 'Vários',
            'classification': 'a_classificar' if entry['project'] == 'A classificar' else 'vinculo_conhecido',
            **({'source_url': source_url} if source_url else {}),
        })
    if any(value > 60.001 for value in totals.values()):
        raise core.SafeError('A coleta própria excedeu 60 segundos em um minuto; fallback ativado.')
    return result, captured, coverage
