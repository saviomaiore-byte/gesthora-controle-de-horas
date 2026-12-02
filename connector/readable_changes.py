"""Arquivos alterados em frases que qualquer pessoa entende. Função pura."""
import re

MAX_SENTENCE = 200
MAX_DB_SENTENCES = 3
_PREFIX = re.compile(r'^\w+(?:\([^)]*\))?!?:\s*')
_CATEGORIES = (
    ('aparência do sistema', lambda p, name: name.endswith(('.css', '.scss', '.less'))),
    ('testes automáticos', lambda p, name: name.startswith('test_') or '.test.' in name
     or '/tests/' in '/' + p),
    ('documentação', lambda p, name: name.endswith('.md') or '/docs/' in '/' + p),
    ('configurações', lambda p, name: name.endswith(('.json', '.yml', '.yaml', '.toml'))),
)


def join_pt(items):
    items = list(items)
    if len(items) < 2:
        return ''.join(items)
    return ', '.join(items[:-1]) + ' e ' + items[-1]


def commit_subject(raw):
    return _PREFIX.sub('', (raw or '').strip()).strip()


def migration_sentence(sql_text):
    lines = []
    for line in (sql_text or '').splitlines():
        if not line.startswith('--'):
            break
        lines.append(line[2:].strip())
    text = ' '.join(part for part in lines if part)
    if not text:
        return ''
    end = text.find('. ')
    text = text if end < 0 else text[:end + 1]
    if len(text) > MAX_SENTENCE:
        text = text[:MAX_SENTENCE - 1].rstrip() + '…'
    return text if text.endswith(('.', '…')) else text + '.'


def _plural(n, one, many):
    return f'{n} {one if n == 1 else many}'


def _is_migration(path):
    return path.endswith('.sql') and '/migrations/' in '/' + path


def describe_changes(relpaths, names, sentences):
    paths = [str(p).replace('\\', '/') for p in relpaths]
    lowered = sorted(((k.replace('\\', '/').lower(), v) for k, v in names.items()),
                     key=lambda kv: -len(kv[0]))
    sentence_of = {k.replace('\\', '/').lower(): v for k, v in sentences.items()}
    named, categories, parts = [], set(), 0
    phrases, unnamed_db = [], 0
    for path in paths:
        low = path.lower()
        if _is_migration(low):
            sentence = sentence_of.get(low, '').strip()
            if sentence:
                phrase = sentence.rstrip('.…')
                if phrase not in phrases:
                    phrases.append(phrase)
            else:
                unnamed_db += 1
            continue
        hit = next((value for prefix, value in lowered if low.startswith(prefix)), None)
        if hit:
            if hit not in named:
                named.append(hit)
            continue
        name = low.rsplit('/', 1)[-1]
        category = next((label for label, test in _CATEGORIES if test(low, name)), None)
        if category:
            categories.add(category)
        else:
            parts += 1
    items = named + [label for label, _ in _CATEGORIES if label in categories]
    if parts:
        items.append(_plural(parts, 'parte do sistema', 'partes do sistema'))
    # Uma reorganização renomeia dezenas de migrações: três frases bastam, o resto é contado.
    unnamed_db += max(0, len(phrases) - MAX_DB_SENTENCES)
    phrases = phrases[:MAX_DB_SENTENCES]
    db_items = list(phrases)
    if unnamed_db:
        db_items.append(_plural(unnamed_db, 'mudança no banco de dados', 'mudanças no banco de dados'))
    database = join_pt(db_items)
    if phrases:
        database += '.'
    return join_pt(items), database
