"""Título e descrição de uma atividade a partir do que foi aberto, sem IA.

Função pura: não acessa banco nem rede. Assuntos sensíveis são descartados e
dados pessoais mascarados aqui, antes de o texto sair do computador.
"""
import collections
import datetime as dt
import re
import unicodedata

Piece = collections.namedtuple('Piece', 'start end seconds key label app url title')
# O que foi feito no período, já em texto legível. files: {nome minúsculo: 'Salvou' | 'Consultou'}.
Evidence = collections.namedtuple('Evidence', 'project commits changed database files')

# Brasília não tem horário de verão desde 2019; evita depender de tzdata no .exe.
BRASILIA = dt.timezone(dt.timedelta(hours=-3))
MIN_CONTEXT_SECONDS = 300
MIN_ITEM_SECONDS = 60
MAX_ITEMS = 8
SUBJECT_SHARE = 0.6
MAX_TITLE = 160
MAX_DETAIL = 2000
MAX_ITEM_TEXT = 110
MAX_COMMITS = 5
MAX_COMMIT_TEXT = 140

# Camada 1: programa e site, por nome exato (o site inclui subdomínios).
PERSONAL_PROCESSES = frozenset((
    'discord', 'signal', 'skype', 'slack', 'whatsapp', 'whatsapp.root', 'telegram', 'messenger', 'keepass', 'keepassxc',
    'dashlane', 'nordpass', 'enpass', 'protonpass', 'bitwarden', '1password', 'lastpass'))
PERSONAL_HOSTS = frozenset((
    'whatsapp.com', 'telegram.org', 't.me', 'discord.com', 'slack.com', 'signal.org', 'skype.com',
    'messenger.com', 'instagram.com', 'facebook.com', 'tiktok.com', 'twitter.com', 'x.com', 'threads.net',
    'threads.com', 'linkedin.com', 'proton.me', 'bitwarden.com', '1password.com', 'lastpass.com',
    'dashlane.com', 'nordpass.com', 'enpass.io', 'nubank.com.br', 'bradesco.com.br',
    'bradesconetempresa.b.br', 'itau.com.br', 'santander.com.br', 'sicoob.com.br', 'sicredi.com.br', 'bb.com.br',
    'bancobrasil.com.br', 'inter.co', 'bancointer.com.br', 'caixa.gov.br', 'picpay.com',
    'mercadopago.com.br', 'mercadopago.com', 'c6bank.com.br', 'btgpactual.com', 'safra.com.br', 'xpi.com.br', 'xp.com.br',
    'pagbank.com.br', 'pagseguro.uol.com.br', 'stone.com.br', 'banrisul.com.br', 'original.com.br'))
# Camada 2: o título. "Banco" sozinho fica de fora: "banco de dados" é trabalho.
SENSITIVE = re.compile(
    r'whats\s?app|telegram|messenger|instagram|facebook|tiktok|twitter|discord|\bskype\b|\bslack\b|'
    r'^(?:chat|bate-papo)\s*\|.*teams|bitwarden|1password|keepass|lastpass|dashlane|nordpass|'
    r'proton pass|enpass|senha|password', re.I)
BANKS = re.compile(
    r'nubank|bradesco|ita[uú](?:\b|bba)|santander|sicoob|sicredi|banco do brasil|banco inter|'
    r'caixa econ[oô]mica|gerenciador caixa|internet banking|picpay|mercado pago|c6 bank|btg pactual|'
    r'banco safra|pagbank', re.I)
# Extrato e conciliação em arquivo são trabalho contábil.
_FILE = re.compile(r'\.(?:xls[xmb]?|csv|pdf|docx?|pptx?|txt|ofx|xml|zip)\b', re.I)
_BROWSER = re.compile(
    r'\s+[-—–]\s+(?:(?:Trabalho|Pessoal|Work|Personal|Perfil \d+|Profile \d+)\s+[-—–]\s+)?'
    r'(?:Microsoft Edge|Google Chrome|Mozilla Firefox)$', re.I)
_UUID = re.compile(r'(?<![0-9a-f])[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}(?![0-9a-f])', re.I)
_EMAIL = re.compile(r'[\w.+-]+@[\w-]+(?:\.[\w-]+)+')
_NFE_KEY = re.compile(r'(?<!\d)(?:\d{4}\s?){10}\d{4}(?!\d)')
_CNPJ = re.compile(
    r'(?<!\w)(?:[A-Z0-9]{2}\.[A-Z0-9]{3}\.[A-Z0-9]{3}/?[A-Z0-9]{4}-?\d{2}'
    r'|\d{2}[.\s]?\d{3}[.\s]?\d{3}[/\s]?\d{4}[-\s]?\d{2}'
    r'|(?=(?:[A-Z]*\d){6})\d[A-Z0-9]{11}\d{2})(?!\w)', re.I)
_CPF = re.compile(r'(?<!\d)\d{3}\.\d{3}\.\d{3}[-/\s]?\d{2}(?!\d)')
_CPF_BARE = re.compile(r'(?<!\d)\d{3}\s?\d{3}\s?\d{3}[-\s]?\d{2}(?!\d)')
_PHONE = re.compile(
    r'(?<!\w)(?:\+55[\s.-]?\(?\d{2}\)?[\s.-]?\d{4,5}[\s.-]?\d{4}'
    r'|\(\d{2}\)\s?\d{4,5}[\s.-]?\d{4}'
    r'|[1-9]\d[\s.-]?9\d{4}[\s.-]?\d{4}'
    r'|(?:[1-9]\d\s)?(?!(?:19|20)\d\d-)[2-5]\d{3}-\d{4})(?!\w)')


def _valid_cpf(match):
    digits = [int(c) for c in match.group() if c.isdigit()]
    for size in (9, 10):
        total = sum(d * w for d, w in zip(digits, range(size + 1, 1, -1)))
        if total * 10 % 11 % 10 != digits[size]:
            return False
    return len(set(digits)) > 1


def mask(text):
    # Identificadores internos (perfil, registro) aparecem em frases de migração e commits.
    text = _UUID.sub('[id]', text)
    text = _EMAIL.sub('[e-mail]', text)
    text = _NFE_KEY.sub('[doc]', text)
    text = _CNPJ.sub('[doc]', text)
    text = _CPF.sub('[doc]', text)
    # Onze dígitos soltos também são número de pedido: só mascara CPF válido.
    text = _CPF_BARE.sub(lambda m: '[doc]' if _valid_cpf(m) else m.group(), text)
    return _PHONE.sub('[telefone]', text)


def _plain(raw):
    """Uma linha, sem caracteres invisíveis que burlariam os filtros."""
    text = unicodedata.normalize('NFKC', str(raw or ''))
    return ' '.join(''.join(c for c in text if unicodedata.category(c) != 'Cf').split())


def _sensitive_text(text):
    return bool(SENSITIVE.search(text) or (BANKS.search(text) and not _FILE.search(text)))


def _personal_context(key):
    kind, _, name = key.partition(':')
    if kind == 'app':
        return name.split(':')[0].removesuffix('.exe') in PERSONAL_PROCESSES
    parts = name.split(':')[0].split('.')
    return kind == 'site' and any('.'.join(parts[n:]) in PERSONAL_HOSTS for n in range(len(parts)))


def clean_title(raw, app):
    text = _plain(raw)
    text = re.sub(r'^(?:\(\d+\+?\)\s*|[●•*✳◐◑◒◓⠀-⣿]\s*)+', '', text)
    text = _BROWSER.sub('', text)
    text = re.sub(r'\s+e mais \d+ p[áa]ginas?.*$', '', text, flags=re.I)
    if app:
        text = re.sub(r'\s+[-—–]\s+' + re.escape(app) + r'$', '', text, flags=re.I)
    text = re.sub(r'[?#]\S*=\S*', '', text)
    text = re.sub(r'\b(?=[0-9a-f]*\d)[0-9a-f]{16,}\b', '', text, flags=re.I)
    text = ' '.join(text.split()).strip(' -—–|·')
    generic = {str(app or '').casefold(), str(app or '').casefold().removesuffix('.exe')}
    if text.casefold() in generic or re.fullmatch(r'[\w.-]+\.exe', text, re.I):
        return ''
    return text


def _short(text, limit):
    return text if len(text) <= limit else text[:limit - 1].rstrip() + '…'


def _whole(label):
    """O rótulo chega cortado em 145-160: descarta o fim, que pode ser meio CPF."""
    return label if len(label) < 145 else label.rsplit(' ', 1)[0]


def _minutes(seconds):
    return max(1, round(seconds / 60))


def _safe(raw, app):
    return '' if _sensitive_text(_plain(raw)) else mask(clean_title(raw, app))


def _clip(piece, cut):
    """Parte da peça posterior ao último registro, com o tempo proporcional."""
    if cut is None or piece.start >= cut:
        return piece
    if piece.end <= cut:
        return None
    share = (piece.end - cut).total_seconds() / (piece.end - piece.start).total_seconds()
    return piece._replace(start=cut, seconds=piece.seconds * share)


def _contains(text, part):
    """Palavras inteiras: "A" não está em "Portal"."""
    return bool(part) and bool(re.search(r'(?<!\w)' + re.escape(part) + r'(?!\w)', text, re.I))


def _title(key, label, ranked, total):
    """Contexto mais o assunto dominante, sem repetir um dentro do outro.

    Em sites, o rótulo é o título da última página aberta: se for só uma das
    páginas visitadas, não representa o contexto inteiro.
    """
    if not ranked:
        return label
    subject, seconds = ranked[0]
    dominant = seconds / total >= SUBJECT_SHARE
    if key.startswith('site:') and label and any(text.startswith(label[:60]) for text, _ in ranked):
        return subject if dominant else key[5:].removeprefix('www.')
    if not dominant or _contains(label, subject):
        return label
    if not label or _contains(subject, label):
        return subject
    return f'{label} – {subject}'


def _evidence_text(raw):
    text = _plain(raw)
    return '' if _sensitive_text(text) else mask(text)


def _cap(text):
    return text[:1].upper() + text[1:]


def _ask(evidence, key, label, first, last):
    if evidence is None:
        return None
    try:
        return evidence(key, label, first, last)
    except Exception:
        return None  # evidência é extra: sem ela a descrição sai como antes


def _verb(text, files):
    return next((verb for name, verb in files.items() if _contains(text, name)), '')


def _row(key, pieces, cut, evidence=None):
    total = sum(p.seconds for p in pieces)
    if total < MIN_CONTEXT_SECONDS:
        return None
    first, last = min(p.start for p in pieces), max(p.end for p in pieces)
    newest = max(pieces, key=lambda p: p.end)
    title = detail = ''
    if not (_personal_context(key) or SENSITIVE.search(key)):
        spent = collections.Counter()
        for p in pieces:
            text = '' if _sensitive_text(_plain(p.url)) else _safe(p.title, p.app)
            if text:
                spent[_short(text, MAX_ITEM_TEXT)] += p.seconds
        ranked = spent.most_common()
        label = '' if _sensitive_text(_plain(newest.url)) else _safe(_whole(newest.label), newest.app)
        title = _short(_title(key, label, ranked, total), MAX_TITLE)
        shown = [item for item in ranked[:MAX_ITEMS] if item[1] >= MIN_ITEM_SECONDS]
        rest = sum(s for _, s in ranked) - sum(s for _, s in shown)
        found = _ask(evidence, key, newest.label, first, last)
        report = []
        files = {}
        if found:
            commits = [c for c in (_evidence_text(c).rstrip('.') for c in found.commits) if c][:MAX_COMMITS]
            changed = _evidence_text(found.changed).rstrip('.')
            database = _evidence_text(found.database).rstrip('.')
            project = _evidence_text(found.project)
            files = found.files or {}
            if commits:
                title = _short(_cap(commits[0]) + (f' · {project}' if project else ''), MAX_TITLE)
                done = [_short(_cap(c), MAX_COMMIT_TEXT) for c in commits]
                # Um por linha: os assuntos já usam ';' e ':' e viravam um parágrafo ilegível.
                report += [f'Concluído: {done[0]}.'] if len(done) == 1 else \
                    ['Concluído:'] + [f'- {c}' for c in done]
            if changed:
                report.append(f'Em andamento: {changed}.')
            if database:
                report.append(f'Banco de dados: {database}.')
        if shown or report:
            lines = [f'{_minutes(total)} min, entre {first.astimezone(BRASILIA):%H:%M}'
                     f' e {last.astimezone(BRASILIA):%H:%M}']
            if report:
                lines += report
            else:
                for text, s in shown:
                    verb = _verb(text, files)
                    lines.append(f'- {verb + " " if verb else ""}{text} ({_minutes(s)} min)')
                if rest >= MIN_ITEM_SECONDS:
                    lines.append(f'- outros ({_minutes(rest)} min)')
            detail = _short('\n'.join(lines), MAX_DETAIL)
    return {'context_key': key, 'title': title, 'detail': detail,
            'covered_from': cut.isoformat() if cut else None,
            'covered_until': last.isoformat(), 'active_seconds': round(total, 3)}


def build(pieces, registered_until, evidence=None):
    """evidence(key, label, first, last) -> Evidence | None, opcional e nunca obrigatória."""
    grouped = collections.defaultdict(list)
    for piece in pieces:
        kept = _clip(piece, registered_until.get(piece.key))
        if kept and kept.seconds > 0:
            grouped[kept.key].append(kept)
    rows = (_row(key, group, registered_until.get(key), evidence) for key, group in sorted(grouped.items()))
    return [row for row in rows if row]
