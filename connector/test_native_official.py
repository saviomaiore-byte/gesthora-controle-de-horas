import datetime as dt
from pathlib import Path
import sqlite3
import tempfile
import unittest

import hour_counter as core
import native_official


class NativeOfficialTests(unittest.TestCase):

    def test_iter_pieces_exposes_unbucketed_evidence(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'queue.sqlite3'
            db = sqlite3.connect(path)
            db.execute("""create table native_events(
                id integer primary key,day text,started_at text,ended_at text,
                app text,title blob,state text,active_seconds real,observed_seconds real)""")
            db.execute("""create table browser_events(
                id integer primary key,captured_at text,day text,browser text,
                host text,title blob,event text,event_id text,conv_id text,source_url blob)""")
            db.execute("""insert into native_events values(
                1,'2026-09-30','2026-09-30T06:00:00-03:00',
                '2026-09-30T06:02:00-03:00','EXCEL.EXE',?,
                'active',120,120)""", (b'Orcamento2026.xlsx - Excel',))
            db.commit(); db.close()
            pieces, captured, coverage = native_official.iter_pieces(
                path, dt.date(2026, 9, 30), lambda value: value, core)
            self.assertEqual(len(pieces), 1)
            start, end, active_seconds, context_key, context_label, project_hint, app_label = pieces[0][:7]
            self.assertEqual((end - start).total_seconds(), 120)
            self.assertAlmostEqual(active_seconds, 120, places=2)
            self.assertTrue(context_key.startswith('app:excel.exe:'))
            self.assertEqual(context_label, 'Orcamento2026.xlsx - Excel')
            self.assertAlmostEqual(coverage, 120, places=2)

    def test_browser_contexts_are_split_by_minute_without_overcount(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'queue.sqlite3'
            db = sqlite3.connect(path)
            db.execute("""create table native_events(
                id integer primary key,day text,started_at text,ended_at text,
                app text,title blob,state text,active_seconds real,observed_seconds real)""")
            db.execute("""create table browser_events(
                id integer primary key,captured_at text,day text,browser text,
                host text,title blob,event text,event_id text,conv_id text,source_url blob)""")
            db.execute("""insert into native_events values(
                1,'2026-09-30','2026-09-30T06:00:00-03:00',
                '2026-09-30T06:01:00-03:00','msedge.exe',?,
                'active',60,60)""", (b'Edge',))
            db.executemany("""insert into browser_events
                (id,captured_at,day,browser,host,title,event,event_id) values(?,?,'2026-09-30','edge','example.com',?,'heartbeat',?)""", [
                (1,'2026-09-30T06:00:00-03:00',b'Projeto', '00000000-0000-4000-8000-000000000001'),
                (2,'2026-09-30T06:00:30-03:00',b'Projeto', '00000000-0000-4000-8000-000000000002'),
            ])
            db.commit(); db.close()
            rows, _, coverage = native_official.collect(
                path, dt.date(2026,9,30), lambda value: value, core)
            self.assertAlmostEqual(sum(r['active_seconds'] for r in rows), 60, places=2)
            self.assertLessEqual(max(r['active_seconds'] for r in rows), 60)
            self.assertTrue(any(r['context_key'].startswith('site:example.com') for r in rows))
            self.assertAlmostEqual(coverage, 60, places=2)

    def test_distinct_paths_on_same_site_are_preserved_as_separate_rows(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'queue.sqlite3'
            db = sqlite3.connect(path)
            db.execute("""create table native_events(
                id integer primary key,day text,started_at text,ended_at text,
                app text,title blob,state text,active_seconds real,observed_seconds real)""")
            db.execute("""create table browser_events(
                id integer primary key,captured_at text,day text,browser text,
                host text,title blob,event text,event_id text,conv_id text,source_url blob)""")
            db.execute("""insert into native_events values(
                1,'2026-09-30','2026-09-30T06:00:00-03:00',
                '2026-09-30T06:01:00-03:00','msedge.exe',?,'active',60,60)""", (b'Editor',))
            db.executemany("""insert into browser_events
                (id,captured_at,day,browser,host,title,event,event_id,source_url)
                values(?,?,'2026-09-30','edge','example.com',?,'heartbeat',?,?)""", [
                (1,'2026-09-30T06:00:00-03:00',b'Editor','00000000-0000-4000-8000-000000000001',b'https://example.com/a'),
                (2,'2026-09-30T06:00:30-03:00',b'Editor','00000000-0000-4000-8000-000000000002',b'https://example.com/b'),
            ])
            db.commit(); db.close()
            rows, _, _ = native_official.collect(path, dt.date(2026, 9, 30), lambda value: value, core)
            by_url = {row['source_url']: row['active_seconds'] for row in rows}
            self.assertEqual(by_url, {'https://example.com/a': 30, 'https://example.com/b': 30})

    def test_document_titles_split_into_separate_contexts(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'queue.sqlite3'
            db = sqlite3.connect(path)
            db.execute("""create table native_events(
                id integer primary key,day text,started_at text,ended_at text,
                app text,title blob,state text,active_seconds real,observed_seconds real)""")
            db.execute("""create table browser_events(
                id integer primary key,captured_at text,day text,browser text,
                host text,title blob,event text,event_id text,conv_id text,source_url blob)""")
            db.executemany("""insert into native_events values(
                ?,'2026-09-30',?,?,'EXCEL.EXE',?,'active',60,60)""", [
                (1, '2026-09-30T06:00:00-03:00', '2026-09-30T06:01:00-03:00', b'Orcamento2026.xlsx - Excel'),
                (2, '2026-09-30T06:01:00-03:00', '2026-09-30T06:02:00-03:00', b'ContratoClienteX.xlsx - Excel'),
            ])
            db.commit(); db.close()
            rows, _, coverage = native_official.collect(
                path, dt.date(2026, 9, 30), lambda value: value, core)
            self.assertEqual(len({r['context_key'] for r in rows}), 2)
            self.assertTrue(all(r['context_key'].startswith('app:excel.exe:') for r in rows))
            self.assertEqual({r['context_label'] for r in rows}, {
                'Orcamento2026.xlsx - Excel', 'ContratoClienteX.xlsx - Excel'})
            self.assertAlmostEqual(coverage, 120, places=2)

    def test_conv_id_separates_browser_conversations_sharing_a_title(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'queue.sqlite3'
            db = sqlite3.connect(path)
            db.execute("""create table native_events(
                id integer primary key,day text,started_at text,ended_at text,
                app text,title blob,state text,active_seconds real,observed_seconds real)""")
            db.execute("""create table browser_events(
                id integer primary key,captured_at text,day text,browser text,
                host text,title blob,event text,event_id text,conv_id text,source_url blob)""")
            db.execute("""insert into native_events values(
                1,'2026-09-30','2026-09-30T06:00:00-03:00',
                '2026-09-30T06:01:00-03:00','msedge.exe',?,
                'active',60,60)""", (b'Edge',))
            db.executemany("""insert into browser_events
                (id,captured_at,day,browser,host,title,event,event_id,conv_id)
                values(?,?,'2026-09-30','edge','claude.ai',?,'heartbeat',?,?)""", [
                (1, '2026-09-30T06:00:00-03:00', b'Revis\xc3\xa3o de contrato',
                 '00000000-0000-4000-8000-000000000001', 'a' * 20),
                (2, '2026-09-30T06:00:30-03:00', b'Revis\xc3\xa3o de contrato',
                 '00000000-0000-4000-8000-000000000002', 'b' * 20),
            ])
            db.commit(); db.close()
            rows, _, coverage = native_official.collect(
                path, dt.date(2026, 9, 30), lambda value: value, core)
            self.assertEqual(len({r['context_key'] for r in rows}), 2)
            self.assertTrue(all(r['context_key'].startswith('app:claude.exe:') for r in rows))
            self.assertAlmostEqual(coverage, 60, places=2)


class TitleSinkTests(unittest.TestCase):
    """O título original só sai por title_sink; as peças oficiais não mudam."""

    def read(self, with_sink=True):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'queue.sqlite3'
            db = sqlite3.connect(path)
            db.execute("""create table native_events(
                id integer primary key,day text,started_at text,ended_at text,app text,title blob,
                state text,active_seconds real,observed_seconds real,media_data blob)""")
            db.execute("""create table browser_events(
                id integer primary key,captured_at text,day text,browser text,
                host text,title blob,event text,event_id text,conv_id text,source_url blob)""")
            media = ('{"browser":"edge","host":"meet.google.com","kind":"meeting",'
                     '"title":"Reuniao X"}').encode()
            db.executemany('insert into native_events values(?,?,?,?,?,?,?,?,?,?)', [
                (1, '2026-09-30', '2026-09-30T06:00:00-03:00', '2026-09-30T06:00:30-03:00',
                 'msedge.exe', b'Titulo da janela', 'active', 30, 30, None),
                (2, '2026-09-30', '2026-09-30T06:01:00-03:00', '2026-09-30T06:02:00-03:00',
                 'EXCEL.EXE', b'Notas.xlsx - Excel', 'active', 60, 60, None),
                (3, '2026-09-30', '2026-09-30T06:03:00-03:00', '2026-09-30T06:04:00-03:00',
                 'msedge.exe', b'', 'passive', 60, 60, media),
                (4, '2026-09-30', '2026-09-30T06:05:00-03:00', '2026-09-30T06:06:00-03:00',
                 'msedge.exe', b'Segredo', 'private', 60, 60, None)])
            db.execute("""insert into browser_events(id,captured_at,day,browser,host,title,event,source_url)
                values(1,'2026-09-30T06:00:00-03:00','2026-09-30','edge','example.com',?,'heartbeat',?)""",
                       (b'Titulo da aba', b'https://example.com/notas'))
            db.commit(); db.close()
            seen = []
            extra = {'title_sink': lambda *row: seen.append(row)} if with_sink else {}
            pieces = native_official.iter_pieces(
                path, dt.date(2026, 9, 30), lambda value: value, core, captured='x', **extra)
            return pieces, seen

    def test_each_source_delivers_its_own_title(self):
        _, seen = self.read()
        self.assertEqual([row[7] for row in seen],
                         ['Titulo da aba', 'Notas.xlsx - Excel', 'Reuniao X'])
        self.assertEqual(seen[0][6], 'https://example.com/notas')
        self.assertEqual(seen[1][5], core.app_name('EXCEL.EXE'))

    def test_sink_does_not_change_the_official_pieces(self):
        with_sink, seen = self.read()
        self.assertEqual(with_sink, self.read(with_sink=False)[0])
        self.assertEqual(len(seen), len(with_sink[0]))

    def test_private_window_never_reaches_the_sink(self):
        self.assertNotIn('Segredo', repr(self.read()[1]))


if __name__ == '__main__':
    unittest.main()
