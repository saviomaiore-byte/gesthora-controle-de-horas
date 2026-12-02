import datetime as dt
import json
import os
import shutil
import subprocess
import tempfile
import time
import unittest
from unittest import mock

import work_evidence as we

UTC = dt.timezone.utc
HAS_GIT = shutil.which('git') is not None


def ts(value):
    return value.timestamp()


def touch(path, when):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    if not os.path.exists(path):
        with open(path, 'w', encoding='utf-8') as handle:
            handle.write('x')
    os.utime(path, (ts(when), ts(when)))


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.now = dt.datetime.now(UTC).replace(microsecond=0)
        self.start = self.now - dt.timedelta(hours=1)
        self.end = self.now


class WorkspaceTests(Base):
    def write_ws(self, name, folder, when):
        path = os.path.join(self.tmp, name, 'workspace.json')
        os.makedirs(os.path.dirname(path))
        with open(path, 'w', encoding='utf-8') as handle:
            json.dump({'folder': folder}, handle)
        os.utime(path, (when, when))

    def test_workspace_paths_latest_wins(self):
        self.write_ws('a', 'file:///c%3A/velho/Projeto%20X', 1000)
        self.write_ws('b', 'file:///i%3A/novo/Projeto%20X', 2000)
        self.write_ws('c', 'vscode-remote://wsl/home/outro', 3000)
        self.write_ws('d', 'file://servidor/share/Rede', 1000)
        paths = we.workspace_paths(self.tmp)
        self.assertEqual(paths['projeto x'], os.path.normpath('i:/novo/Projeto X'))
        self.assertNotIn('outro', paths)
        self.assertEqual(paths['rede'], r'\\servidor\share\Rede')

    def test_workspace_paths_prefers_the_folder_used_last(self):
        # workspace.json é gravado uma vez; state.vscdb muda a cada uso.
        self.write_ws('velha', 'file:///c%3A/copia/GestHora', 3000)
        self.write_ws('atual', 'file:///i%3A/trabalho/GestHora', 1000)
        for name, used in (('velha', 3500), ('atual', 9000)):
            db = os.path.join(self.tmp, name, 'state.vscdb')
            open(db, 'w').close()
            os.utime(db, (used, used))
        self.assertEqual(we.workspace_paths(self.tmp)['gesthora'], os.path.normpath('i:/trabalho/GestHora'))

    def test_workspace_paths_also_index_the_part_vscode_shows(self):
        # A janela "x.tsx - 05 - HOUR-COUNTER - Visual Studio Code" vira o rótulo
        # "HOUR-COUNTER - Visual Studio Code": só o último trecho chega ao agente.
        self.write_ws('a', 'file:///i%3A/dev/05%20-%20HOUR-COUNTER', 1000)
        paths = we.workspace_paths(self.tmp)
        self.assertEqual(paths['hour-counter'], os.path.normpath('i:/dev/05 - HOUR-COUNTER'))
        self.assertEqual(paths['05 - hour-counter'], os.path.normpath('i:/dev/05 - HOUR-COUNTER'))

    def test_workspace_paths_missing_dir(self):
        self.assertEqual(we.workspace_paths(os.path.join(self.tmp, 'nada')), {})


@unittest.skipUnless(HAS_GIT, 'git ausente')
class GitTests(Base):
    def git(self, *args, env=None, cwd=None):
        full = dict(os.environ, **(env or {}))
        subprocess.run(['git', '-C', cwd or self.repo, *args], check=True,
                       capture_output=True, env=full)

    def setUp(self):
        super().setUp()
        self.repo = os.path.join(self.tmp, 'repo')
        os.makedirs(self.repo)
        self.git('init', '-q')
        self.git('config', 'user.email', 'eu@x.test')
        self.git('config', 'user.name', 'Eu')
        self.git('config', 'commit.gpgsign', 'false')
        self.commit('base.txt', 'chore: base', self.start - dt.timedelta(days=2))

    def commit(self, rel, message, when, email='eu@x.test'):
        touch(os.path.join(self.repo, rel), when)
        with open(os.path.join(self.repo, rel), 'a', encoding='utf-8') as handle:
            handle.write(message)
        os.utime(os.path.join(self.repo, rel), (ts(when), ts(when)))
        self.git('add', '-A')
        stamp = when.isoformat()
        self.git('commit', '-q', '-m', message, '--author', f'Outro <{email}>',
                 env={'GIT_AUTHOR_DATE': stamp, 'GIT_COMMITTER_DATE': stamp})

    def test_git_commit_in_window_by_author(self):
        self.commit('a.txt', 'feat: dentro', self.start + dt.timedelta(minutes=10))
        self.commit('b.txt', 'feat: de outra pessoa', self.start + dt.timedelta(minutes=15),
                    email='outra@x.test')
        self.commit('c.txt', 'feat: dentro', self.start + dt.timedelta(minutes=20))
        self.commit('d.txt', 'fix: depois do fim', self.end + dt.timedelta(minutes=20))
        self.commit('e.txt', 'fix: muito depois', self.end + dt.timedelta(minutes=45))
        evidence = we.git_evidence(self.repo, self.start, self.end)
        self.assertEqual(evidence.commits, ['fix: depois do fim', 'feat: dentro'])
        self.assertEqual(set(evidence.committed), {'a.txt', 'c.txt', 'd.txt'})

    def test_git_pending_excludes_committed_and_old(self):
        self.commit('feito.txt', 'feat: feito', self.start + dt.timedelta(minutes=5))
        touch(os.path.join(self.repo, 'novo.txt'), self.start + dt.timedelta(minutes=30))
        touch(os.path.join(self.repo, 'velho.txt'), self.start - dt.timedelta(days=1))
        touch(os.path.join(self.repo, 'feito.txt'), self.start + dt.timedelta(minutes=40))
        touch(os.path.join(self.repo, 'sub', 'dentro.css'), self.start + dt.timedelta(minutes=30))
        evidence = we.git_evidence(self.repo, self.start, self.end)
        self.assertEqual(sorted(evidence.pending), ['novo.txt', 'sub/dentro.css'])

    def test_git_untracked_folder_is_scanned_with_limits(self):
        inside = self.start + dt.timedelta(minutes=30)
        touch(os.path.join(self.repo, 'novo', 'a.ts'), inside)
        touch(os.path.join(self.repo, 'novo', 'node_modules', 'x.js'), inside)
        touch(os.path.join(self.repo, 'novo', 'velho.ts'), self.start - dt.timedelta(days=1))
        evidence = we.git_evidence(self.repo, self.start, self.end)
        self.assertEqual(evidence.pending, ['novo/a.ts'])

    def test_git_subfolder_paths_are_relative_to_opened_folder(self):
        self.commit('app/x.ts', 'feat: app', self.start + dt.timedelta(minutes=5))
        self.commit('fora.ts', 'feat: fora', self.start + dt.timedelta(minutes=6))
        touch(os.path.join(self.repo, 'app', 'y.ts'), self.start + dt.timedelta(minutes=30))
        touch(os.path.join(self.repo, 'outro.ts'), self.start + dt.timedelta(minutes=30))
        evidence = we.git_evidence(os.path.join(self.repo, 'app'), self.start, self.end)
        self.assertEqual(evidence.committed, ['x.ts'])
        self.assertEqual(evidence.pending, ['y.ts'])
        self.assertEqual(evidence.commits, ['feat: app'])

    def test_git_without_email_keeps_pending(self):
        empty = os.path.join(self.tmp, 'global.cfg')
        open(empty, 'w').close()
        self.git('config', '--unset', 'user.email')
        touch(os.path.join(self.repo, 'novo.txt'), self.start + dt.timedelta(minutes=30))
        with mock.patch.dict(os.environ, {'GIT_CONFIG_GLOBAL': empty, 'GIT_CONFIG_NOSYSTEM': '1'}):
            evidence = we.git_evidence(self.repo, self.start, self.end)
        self.assertEqual(evidence.commits, [])
        self.assertEqual(evidence.pending, ['novo.txt'])

    def test_git_uses_automatic_identity_when_email_is_not_configured(self):
        empty = os.path.join(self.tmp, 'global.cfg')
        open(empty, 'w').close()
        self.git('config', '--unset', 'user.email')
        env = {'GIT_CONFIG_GLOBAL': empty, 'GIT_CONFIG_NOSYSTEM': '1'}
        with mock.patch.dict(os.environ, env):
            ident = subprocess.run(['git', '-C', self.repo, 'var', 'GIT_AUTHOR_IDENT'],
                                   capture_output=True, text=True)
            if ident.returncode != 0:
                self.skipTest('git sem identidade automática nesta máquina')
            auto = ident.stdout.split('<', 1)[1].split('>', 1)[0]
            self.commit('auto.txt', 'feat: identidade automática', self.start + dt.timedelta(minutes=5),
                        email=auto)
            evidence = we.git_evidence(self.repo, self.start, self.end)
        self.assertEqual(evidence.commits, ['feat: identidade automática'])

    def test_git_without_commits_keeps_pending(self):
        fresh = os.path.join(self.tmp, 'fresh')
        os.makedirs(fresh)
        self.git('init', '-q', cwd=fresh)
        touch(os.path.join(fresh, 'a.txt'), self.start + dt.timedelta(minutes=30))
        evidence = we.git_evidence(fresh, self.start, self.end)
        self.assertEqual((evidence.commits, evidence.pending), ([], ['a.txt']))

    def test_git_never_takes_the_index_lock(self):
        real = subprocess.run
        seen = []

        def spy(args, **kwargs):
            seen.append(args)
            return real(args, **kwargs)

        with mock.patch('subprocess.run', side_effect=spy):
            we.git_evidence(self.repo, self.start, self.end)
            we.load_names(self.repo)
        git_calls = [a for a in seen if a and a[0] == 'git']
        self.assertTrue(git_calls)
        for args in git_calls:
            self.assertIn('--no-optional-locks', args)

    def test_accented_names_match_between_commit_and_status(self):
        self.commit('apuração.txt', 'feat: apuração', self.start + dt.timedelta(minutes=5))
        touch(os.path.join(self.repo, 'apuração.txt'), self.start + dt.timedelta(minutes=30))
        evidence = we.git_evidence(self.repo, self.start, self.end)
        self.assertIn('apuração.txt', evidence.committed)
        self.assertNotIn('apuração.txt', evidence.pending)

    def test_git_failures_return_none(self):
        plain = os.path.join(self.tmp, 'semgit')
        os.makedirs(plain)
        self.assertIsNone(we.git_evidence(plain, self.start, self.end))
        with mock.patch('subprocess.run', side_effect=subprocess.TimeoutExpired('git', 5)):
            self.assertIsNone(we.git_evidence(self.repo, self.start, self.end))
        with mock.patch('subprocess.run', side_effect=FileNotFoundError):
            self.assertIsNone(we.git_evidence(self.repo, self.start, self.end))

    def test_load_names_folder_then_git_root(self):
        with open(os.path.join(self.repo, '.gesthora-nomes.json'), 'w', encoding='utf-8') as handle:
            json.dump({'app/x.ts': 'tela X', 'outro/y.ts': 'Y', 'App/': 'aplicativo'}, handle)
        os.makedirs(os.path.join(self.repo, 'app'))
        self.assertEqual(we.load_names(os.path.join(self.repo, 'app')),
                         {'x.ts': 'tela X', '': 'aplicativo'})
        self.assertEqual(we.load_names(self.repo)['outro/y.ts'], 'Y')


class FolderTests(Base):
    def test_folder_changes_caps_and_skips(self):
        inside = self.start + dt.timedelta(minutes=10)
        touch(os.path.join(self.tmp, 'src', 'a.ts'), inside)
        touch(os.path.join(self.tmp, 'node_modules', 'b.js'), inside)
        touch(os.path.join(self.tmp, '.git', 'x'), inside)
        touch(os.path.join(self.tmp, 'dist', 'c.js'), inside)
        touch(os.path.join(self.tmp, 'velho.txt'), self.start - dt.timedelta(days=3))
        self.assertEqual(we.folder_changes(self.tmp, self.start, self.end), ['src/a.ts'])
        for n in range(10):
            touch(os.path.join(self.tmp, 'muitos', f'{n}.txt'), inside)
        self.assertLessEqual(len(we.folder_changes(self.tmp, self.start, self.end, max_entries=3)), 3)

    def test_folder_changes_stops_listing_a_huge_folder(self):
        consumed = []

        class Entry:
            name = 'f.txt'
            def is_dir(self, follow_symlinks=False):
                return False
            def stat(self):
                raise OSError

        def endless(_path):
            for n in range(100000):
                consumed.append(n)
                yield Entry()

        class Listing:
            def __init__(self, path):
                self.items = endless(path)
            def __iter__(self):
                return self.items
            def __enter__(self):
                return self
            def __exit__(self, *exc):
                return False

        with mock.patch('work_evidence.os.scandir', Listing):
            we.folder_changes(self.tmp, self.start, self.end, max_entries=50)
        self.assertLessEqual(len(consumed), 51)

    def test_folder_changes_missing(self):
        self.assertEqual(we.folder_changes(os.path.join(self.tmp, 'x'), self.start, self.end), [])


class LoadNamesTests(Base):
    def test_invalid_json(self):
        with open(os.path.join(self.tmp, '.gesthora-nomes.json'), 'w', encoding='utf-8') as handle:
            handle.write('{quebrado')
        with mock.patch('subprocess.run', side_effect=FileNotFoundError):
            self.assertEqual(we.load_names(self.tmp), {})

    def test_migration_sentences(self):
        rel = 'supabase/migrations/1_x.sql'
        path = os.path.join(self.tmp, *rel.split('/'))
        os.makedirs(os.path.dirname(path))
        with open(path, 'w', encoding='utf-8') as handle:
            handle.write('-- Cria equipamentos. Mais.\ncreate table x();')
        self.assertEqual(we.migration_sentences(self.tmp, [rel, 'src/a.ts', 'supabase/migrations/sumiu.sql']),
                         {rel: 'Cria equipamentos.'})


def make_shortcut(lnk, target):
    script = (f"$s=(New-Object -ComObject WScript.Shell).CreateShortcut('{lnk}');"
              f"$s.TargetPath='{target}';$s.Save()")
    try:
        subprocess.run(['powershell', '-NoProfile', '-Command', script], check=True,
                       capture_output=True, timeout=30)
    except Exception:
        return False
    return os.path.exists(lnk)


class RecentTests(Base):
    def setUp(self):
        super().setUp()
        self.recent = os.path.join(self.tmp, 'Recent')
        self.files = os.path.join(self.tmp, 'files')
        os.makedirs(self.recent)
        os.makedirs(self.files)

    def shortcut(self, name, target_when, lnk_when):
        target = os.path.join(self.files, name)
        touch(target, target_when)
        lnk = os.path.join(self.recent, name + '.lnk')
        if not make_shortcut(lnk, target):
            self.skipTest('não foi possível criar atalho')
        os.utime(lnk, (ts(lnk_when), ts(lnk_when)))
        return target, lnk

    def test_parse_lnk(self):
        target, lnk = self.shortcut('Apuração ICMS.xlsx', self.now, self.now)
        with open(lnk, 'rb') as handle:
            self.assertTrue(os.path.samefile(we.parse_lnk(handle.read()), target))
        self.assertIsNone(we.parse_lnk(b'lixo'))
        self.assertIsNone(we.parse_lnk(b''))

    def test_recent_files_verbs(self):
        inside = self.start + dt.timedelta(minutes=10)
        self.shortcut('Apuração ICMS.xlsx', inside, inside)
        self.shortcut('Extrato.pdf', self.start - dt.timedelta(days=5), inside)
        self.shortcut('Antigo.docx', inside, self.start - dt.timedelta(days=1))
        self.shortcut('programa.exe', inside, inside)
        self.assertEqual(we.recent_files(self.recent, self.start, self.end),
                         {'apuração icms.xlsx': 'Salvou', 'extrato.pdf': 'Consultou'})

    def test_recent_index_is_read_once_and_filtered_per_period(self):
        inside = self.start + dt.timedelta(minutes=10)
        self.shortcut('Apuração ICMS.xlsx', inside, inside)
        index = we.recent_index(self.recent)
        with mock.patch('work_evidence.glob.glob', side_effect=AssertionError('relido')):
            self.assertEqual(we.recent_files_in(index, self.start, self.end),
                             {'apuração icms.xlsx': 'Salvou'})
            self.assertEqual(we.recent_files_in(index, self.end + dt.timedelta(hours=1),
                                                self.end + dt.timedelta(hours=2)), {})

    def test_recent_missing_dir(self):
        self.assertEqual(we.recent_files(os.path.join(self.tmp, 'x'), self.start, self.end), {})


if __name__ == '__main__':
    unittest.main()
