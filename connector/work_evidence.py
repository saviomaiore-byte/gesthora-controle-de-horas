"""Evidências locais do que foi feito: commits, arquivos alterados e recentes.

Só lê o disco e chama o git. Nunca levanta exceção: na falha devolve vazio, e a
descrição sai como antes. Caminhos completos nunca saem deste módulo para a rede.
"""
import collections
import datetime as dt
import glob
import json
import os
import re
import struct
import subprocess
import time
import urllib.parse

import readable_changes

GitEvidence = collections.namedtuple('GitEvidence', 'commits committed pending')

NAMES_FILE = '.gesthora-nomes.json'
COMMIT_GRACE = dt.timedelta(minutes=30)
GIT_TIMEOUT = 5
MAX_COMMITS = 500
UNTRACKED_DIR_ENTRIES = 500
UNTRACKED_DIR_SECONDS = 0.5
SKIP_DIRS = frozenset(('node_modules', 'dist', 'build', '.venv', '__pycache__', 'output'))
# Mesmo conjunto de description_builder._FILE (planilhas, PDF, Office, txt, ofx, xml, zip).
FILE_EXTENSIONS = ('.xls', '.xlsx', '.xlsm', '.xlsb', '.csv', '.pdf', '.doc', '.docx',
                   '.ppt', '.pptx', '.txt', '.ofx', '.xml', '.zip')
_NO_WINDOW = getattr(subprocess, 'CREATE_NO_WINDOW', 0)


def _mtime(path):
    return dt.datetime.fromtimestamp(os.stat(path).st_mtime, dt.timezone.utc)


def _inside(when, start, end):
    return start <= when <= end


def workspace_paths(storage_dir):
    found = {}
    try:
        for meta in glob.glob(os.path.join(storage_dir, '*', 'workspace.json')):
            try:
                with open(meta, encoding='utf-8') as handle:
                    folder = json.load(handle).get('folder') or ''
                # workspace.json é gravado só na primeira abertura; state.vscdb, a cada uso.
                used = os.path.join(os.path.dirname(meta), 'state.vscdb')
                stamp = os.stat(used if os.path.exists(used) else meta).st_mtime
            except Exception:
                continue
            if folder.startswith('file:///'):
                path = os.path.normpath(urllib.parse.unquote(folder[len('file:///'):]))
            elif folder.startswith('file://'):
                path = '\\\\' + urllib.parse.unquote(folder[len('file://'):]).replace('/', '\\')
            else:
                continue
            name = path.rstrip('\\/').replace('/', '\\').rsplit('\\', 1)[-1].lower()
            # O VS Code mostra só o trecho depois do último " - " ("05 - X" vira "X").
            for alias in {name, re.split(r'\s[-–—]\s', name)[-1].strip()}:
                if alias and (alias not in found or stamp > found[alias][0]):
                    found[alias] = (stamp, path)
    except Exception:
        return {}
    return {name: path for name, (_, path) in found.items()}


def _git(path, *args):
    # --no-optional-locks: o status não pega index.lock, que travaria o git da pessoa
    # (ou ficaria preso se o timeout matasse o processo). quotePath=false: nomes com
    # acento saem iguais no log e no status.
    result = subprocess.run(
        ['git', '--no-optional-locks', '-c', 'core.quotePath=false', '-C', path, *args],
        capture_output=True, timeout=GIT_TIMEOUT, creationflags=_NO_WINDOW)
    if result.returncode != 0:
        raise RuntimeError('git')
    return result.stdout.decode('utf-8', 'replace')


def git_evidence(path, start, end):
    try:
        prefix = _git(path, 'rev-parse', '--show-prefix').strip()
        try:
            # A identidade que o git usa de fato: o e-mail configurado ou, sem ele, a
            # automática (usuário@máquina), com que os commits do GestHora foram gravados.
            ident = _git(path, 'var', 'GIT_AUTHOR_IDENT')
            email = ident.split('<', 1)[1].split('>', 1)[0].strip().lower()
        except (RuntimeError, IndexError):
            email = ''  # sem identidade não há como saber quais commits são da pessoa
        try:
            log = _git(path, 'log', '-g', 'HEAD', '--no-merges', f'-n{MAX_COMMITS}', '--relative',
                       '--name-only', '--format=%x1e%aI%x1f%ae%x1f%s') if email else ''
        except RuntimeError:
            log = ''  # repositório ainda sem commits
        commits, committed = [], []
        for block in log.split('\x1e')[1:]:
            head, _, names = block.partition('\n')
            when, author, subject = (head.split('\x1f') + ['', '', ''])[:3]
            if author.strip().lower() != email:
                continue
            if not _inside(dt.datetime.fromisoformat(when), start, end + COMMIT_GRACE):
                continue
            files = [name.strip() for name in names.splitlines() if name.strip()]
            if not files:
                continue  # com --relative: commit só de arquivos fora da pasta aberta
            if subject and subject not in commits:
                commits.append(subject)
            for name in files:
                if name not in committed:
                    committed.append(name)
        # 'normal' agrupa pastas não versionadas: 'all' levou 17 s num repositório real.
        status = _git(path, 'status', '--porcelain', '-z', '--untracked-files=normal', '--', '.')
        pending = []
        tokens = status.split('\0')
        index = 0
        while index < len(tokens):
            token = tokens[index]
            index += 1
            if len(token) < 4:
                continue
            if token[0] in 'RC':
                index += 1  # caminho antigo da renomeação
            rel = token[3:]
            if not rel.startswith(prefix):
                continue
            rel = rel[len(prefix):]
            if rel.endswith('/'):
                for inner in folder_changes(os.path.join(path, *rel.rstrip('/').split('/')), start, end,
                                            max_entries=UNTRACKED_DIR_ENTRIES,
                                            max_seconds=UNTRACKED_DIR_SECONDS):
                    if rel + inner not in pending:
                        pending.append(rel + inner)
                continue
            full = os.path.join(path, *rel.split('/'))
            try:
                changed = _inside(_mtime(full), start, end)
            except OSError:
                continue
            if changed and rel not in committed and rel not in pending:
                pending.append(rel)
        return GitEvidence(commits, committed, pending)
    except Exception:
        return None


def folder_changes(path, start, end, max_entries=5000, max_seconds=2.0):
    found = []
    deadline = time.monotonic() + max_seconds
    seen = 0
    stack = ['']
    try:
        while stack:
            rel_dir = stack.pop()
            try:
                # Iterar sem materializar: em drive de rede a listagem inteira demora.
                with os.scandir(os.path.join(path, *rel_dir.split('/')) if rel_dir else path) as entries:
                    for entry in entries:
                        seen += 1
                        if seen > max_entries or time.monotonic() > deadline:
                            return found
                        rel = f'{rel_dir}/{entry.name}' if rel_dir else entry.name
                        try:
                            if entry.is_dir(follow_symlinks=False):
                                if not (entry.name.startswith('.') or entry.name.lower() in SKIP_DIRS):
                                    stack.append(rel)
                            elif _inside(dt.datetime.fromtimestamp(entry.stat().st_mtime, dt.timezone.utc),
                                         start, end):
                                found.append(rel)
                        except OSError:
                            continue
            except OSError:
                continue
    except Exception:
        return found
    return found


def _cstring(data, offset, unicode=False):
    if unicode:
        end = offset
        while end + 1 < len(data) and data[end:end + 2] != b'\0\0':
            end += 2
        return data[offset:end].decode('utf-16-le')
    end = data.index(b'\0', offset)
    raw = data[offset:end]
    try:
        return raw.decode('mbcs')
    except LookupError:
        return raw.decode('latin-1')


def parse_lnk(data):
    """Caminho do alvo de um atalho do Windows (MS-SHLLINK, estrutura LinkInfo)."""
    try:
        if len(data) < 0x4C or struct.unpack_from('<I', data, 0)[0] != 0x4C:
            return None
        flags = struct.unpack_from('<I', data, 0x14)[0]
        offset = 0x4C
        if flags & 0x1:
            offset += 2 + struct.unpack_from('<H', data, offset)[0]
        if not flags & 0x2:
            return None
        info = offset
        header_size, info_flags, _, local_off, network_off, suffix_off = struct.unpack_from(
            '<IIIIII', data, info + 4)
        unicode_local = unicode_suffix = 0
        if header_size >= 0x24:
            unicode_local, unicode_suffix = struct.unpack_from('<II', data, info + 0x1C)
        suffix = (_cstring(data, info + unicode_suffix, True) if unicode_suffix
                  else _cstring(data, info + suffix_off))
        if info_flags & 0x1:
            base = (_cstring(data, info + unicode_local, True) if unicode_local
                    else _cstring(data, info + local_off))
            return base + suffix if base else None
        if info_flags & 0x2:
            net = info + network_off
            net_name = _cstring(data, net + struct.unpack_from('<I', data, net + 8)[0])
            return net_name.rstrip('\\') + ('\\' + suffix if suffix else '')
    except Exception:
        return None
    return None


def recent_index(recent_dir, since=None):
    """Atalhos recentes lidos uma vez: (nome minúsculo, data do atalho, data do alvo ou None).

    since: ignora atalhos anteriores (evita stat de alvos antigos, talvez em rede).
    """
    index = []
    try:
        for lnk in glob.glob(os.path.join(recent_dir, '*.lnk')):
            try:
                opened = _mtime(lnk)
                if since is not None and opened < since:
                    continue
                with open(lnk, 'rb') as handle:
                    target = parse_lnk(handle.read(65536))
                if not target or not target.lower().endswith(FILE_EXTENSIONS):
                    continue
                try:
                    modified = _mtime(target)
                except OSError:
                    modified = None
                index.append((target.replace('/', '\\').rsplit('\\', 1)[-1].lower(), opened, modified))
            except Exception:
                continue
    except Exception:
        return []
    return index


def recent_files_in(index, start, end):
    found = {}
    for name, opened, modified in index:
        if not _inside(opened, start, end):
            continue
        saved = modified is not None and _inside(modified, start, end)
        if found.get(name) != 'Salvou':
            found[name] = 'Salvou' if saved else 'Consultou'
    return found


def recent_files(recent_dir, start, end):
    return recent_files_in(recent_index(recent_dir, since=start), start, end)


def _read_names(file_path):
    with open(file_path, encoding='utf-8') as handle:
        data = json.load(handle)
    if not isinstance(data, dict):
        return {}
    return {str(k).replace('\\', '/'): v.strip() for k, v in data.items()
            if isinstance(v, str) and v.strip()}


def load_names(folder):
    try:
        own = os.path.join(folder, NAMES_FILE)
        if os.path.exists(own):
            return _read_names(own)
        root = _git(folder, 'rev-parse', '--show-toplevel').strip()
        prefix = _git(folder, 'rev-parse', '--show-prefix').strip().lower()
        names = _read_names(os.path.join(root, NAMES_FILE))
        return {k[len(prefix):]: v for k, v in names.items() if k.lower().startswith(prefix)}
    except Exception:
        return {}


def migration_sentences(folder, relpaths):
    found = {}
    for rel in relpaths:
        clean = str(rel).replace('\\', '/')
        if not (clean.lower().endswith('.sql') and '/migrations/' in '/' + clean.lower()):
            continue
        try:
            with open(os.path.join(folder, *clean.split('/')), encoding='utf-8', errors='replace') as handle:
                sentence = readable_changes.migration_sentence(handle.read(4096))
        except Exception:
            continue
        if sentence:
            found[rel] = sentence
    return found
