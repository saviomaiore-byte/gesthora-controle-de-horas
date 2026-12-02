import datetime as dt
from pathlib import Path
import sqlite3
import tempfile
import unittest

import activity_segments as seg
import hour_counter as core
import project_scope


def at(hour, minute, second=0):
    return dt.datetime(2026, 10, 6, hour, minute, second, tzinfo=dt.timezone.utc)


class BuildEpisodesTests(unittest.TestCase):
    def test_adjacent_same_context_pieces_merge_into_one_episode(self):
        pieces = [
            (at(9, 0), at(9, 1), 60.0, 'app:excel.exe:abc', 'Orcamento - Excel', 'A classificar', 'Excel'),
            (at(9, 1), at(9, 2), 60.0, 'app:excel.exe:abc', 'Orcamento - Excel', 'A classificar', 'Excel'),
        ]
        episodes = seg.build_episodes(pieces)
        self.assertEqual(len(episodes), 1)
        episode = episodes[0]
        self.assertEqual(episode.start, at(9, 0))
        self.assertEqual(episode.end, at(9, 2))
        self.assertEqual(episode.active_intervals, [(at(9, 0), at(9, 2))])

    def test_partial_activity_places_interval_at_the_end_of_the_piece(self):
        pieces = [(at(9, 0), at(9, 1), 30.0, 'app:code.exe:ws', 'hour-counter - VS Code', 'A classificar', 'Visual Studio Code')]
        episodes = seg.build_episodes(pieces)
        self.assertEqual(episodes[0].active_intervals, [(at(9, 0, 30), at(9, 1))])

    def test_different_context_keys_never_merge(self):
        pieces = [
            (at(9, 0), at(9, 1), 60.0, 'app:excel.exe:a', 'A.xlsx - Excel', 'A classificar', 'Excel'),
            (at(9, 1), at(9, 2), 60.0, 'app:excel.exe:b', 'B.xlsx - Excel', 'A classificar', 'Excel'),
        ]
        episodes = seg.build_episodes(pieces)
        self.assertEqual(len(episodes), 2)

    def test_a_gap_between_same_context_pieces_starts_a_new_episode(self):
        pieces = [
            (at(9, 0), at(9, 1), 60.0, 'app:excel.exe:a', 'A.xlsx - Excel', 'A classificar', 'Excel'),
            (at(9, 5), at(9, 6), 60.0, 'app:excel.exe:a', 'A.xlsx - Excel', 'A classificar', 'Excel'),
        ]
        episodes = seg.build_episodes(pieces)
        self.assertEqual(len(episodes), 2)

    def test_partial_then_full_keeps_intervals_separate(self):
        # Trecho parcial seguido de trecho cheio: a lacuna ociosa no meio nao
        # pode desaparecer na juncao, senao o tempo ativo seria inflado.
        pieces = [
            (at(9, 0), at(9, 1), 30.0, 'app:excel.exe:a', 'A.xlsx - Excel', 'A classificar', 'Excel'),
            (at(9, 1), at(9, 2), 60.0, 'app:excel.exe:a', 'A.xlsx - Excel', 'A classificar', 'Excel'),
        ]
        episodes = seg.build_episodes(pieces)
        self.assertEqual(episodes[0].active_intervals, [(at(9, 0, 30), at(9, 2))])
        total = sum((fim - ini).total_seconds() for ini, fim in episodes[0].active_intervals)
        self.assertAlmostEqual(total, 90.0, places=6)


class SplitByScopeTests(unittest.TestCase):
    def test_episode_entirely_outside_any_session_has_no_project(self):
        episode = seg.Episode(at(9, 0), at(9, 10), 'app:code.exe:ws', 'ws - VS Code', [(at(9, 0), at(9, 10))])
        pieces = seg.split_by_scope([episode], [], now=at(10, 0))
        self.assertEqual(len(pieces), 1)
        self.assertIsNone(pieces[0].project_id)
        self.assertIsNone(pieces[0].scope_session_id)
        self.assertEqual((pieces[0].start, pieces[0].end), (at(9, 0), at(9, 10)))

    def test_episode_fully_inside_one_session_gets_its_project(self):
        episode = seg.Episode(at(9, 1), at(9, 5), 'app:code.exe:ws', 'ws - VS Code', [(at(9, 1), at(9, 5))])
        session = {'session_id': 's1', 'project_id': 'proj-a',
                   'started_at': at(9, 0).timestamp(), 'ended_at': at(9, 10).timestamp()}
        pieces = seg.split_by_scope([episode], [session], now=at(10, 0))
        self.assertEqual(len(pieces), 1)
        self.assertEqual(pieces[0].project_id, 'proj-a')
        self.assertEqual(pieces[0].scope_session_id, 's1')

    def test_episode_spanning_a_session_boundary_splits_with_no_gap_or_overlap(self):
        episode = seg.Episode(at(9, 2), at(9, 8), 'app:code.exe:ws', 'ws - VS Code',
                              [(at(9, 2), at(9, 8))])
        sessions = [
            {'session_id': 'a', 'project_id': 'proj-a',
             'started_at': at(9, 0).timestamp(), 'ended_at': at(9, 5).timestamp()},
            {'session_id': 'b', 'project_id': 'proj-b',
             'started_at': at(9, 5).timestamp(), 'ended_at': at(9, 10).timestamp()},
        ]
        pieces = seg.split_by_scope([episode], sessions, now=at(10, 0))
        self.assertEqual(len(pieces), 2)
        first, second = sorted(pieces, key=lambda p: p.start)
        self.assertEqual((first.start, first.end, first.project_id), (at(9, 2), at(9, 5), 'proj-a'))
        self.assertEqual((second.start, second.end, second.project_id), (at(9, 5), at(9, 8), 'proj-b'))
        total_active = sum((p.end - p.start).total_seconds() for p in pieces)
        self.assertEqual(total_active, 360)  # nenhum segundo perdido ou dobrado

    def test_still_open_session_extends_up_to_now(self):
        episode = seg.Episode(at(9, 0), at(9, 10), 'app:code.exe:ws', 'ws - VS Code',
                              [(at(9, 0), at(9, 10))])
        session = {'session_id': 's1', 'project_id': 'proj-a',
                   'started_at': at(9, 0).timestamp(), 'ended_at': None}
        pieces = seg.split_by_scope([episode], [session], now=at(9, 30))
        self.assertEqual(len(pieces), 1)
        self.assertEqual(pieces[0].project_id, 'proj-a')

    def test_active_intervals_are_clipped_without_losing_or_duplicating_seconds(self):
        # O corte precisa repartir tambem os intervalos ativos: somar os dois
        # lados tem de dar exatamente o ativo original, nem mais nem menos.
        episode = seg.Episode(at(9, 0), at(9, 10), 'app:code.exe:ws', 'ws - VS Code',
                              [(at(9, 1), at(9, 4)), (at(9, 6), at(9, 9))])
        sessions = [{'session_id': 'a', 'project_id': 'proj-a',
                     'started_at': at(9, 0).timestamp(), 'ended_at': at(9, 5).timestamp()}]
        pieces = seg.split_by_scope([episode], sessions, now=at(10, 0))
        ativo = sum((b - a).total_seconds()
                    for p in pieces for a, b in p.active_intervals)
        self.assertAlmostEqual(ativo, 360.0, places=6)
        dentro = [p for p in pieces if p.project_id == 'proj-a']
        self.assertEqual(sum((b - a).total_seconds()
                             for p in dentro for a, b in p.active_intervals), 180.0)

    def test_episode_fully_inside_one_session_with_client_gets_its_client(self):
        episode = seg.Episode(at(9, 1), at(9, 5), 'app:code.exe:ws', 'ws - VS Code', [(at(9, 1), at(9, 5))])
        session = {'session_id': 's1', 'project_id': 'proj-a', 'client_id': 'cli-x',
                   'started_at': at(9, 0).timestamp(), 'ended_at': at(9, 10).timestamp()}
        pieces = seg.split_by_scope([episode], [session], now=at(10, 0))
        self.assertEqual(len(pieces), 1)
        self.assertEqual(pieces[0].client_id, 'cli-x')

    def test_switching_client_within_the_same_project_splits_without_gap(self):
        episode = seg.Episode(at(9, 2), at(9, 8), 'app:code.exe:ws', 'ws - VS Code', [(at(9, 2), at(9, 8))])
        sessions = [
            {'session_id': 'a', 'project_id': 'proj-a', 'client_id': 'cli-x',
             'started_at': at(9, 0).timestamp(), 'ended_at': at(9, 5).timestamp()},
            {'session_id': 'b', 'project_id': 'proj-a', 'client_id': 'cli-y',
             'started_at': at(9, 5).timestamp(), 'ended_at': at(9, 10).timestamp()},
        ]
        pieces = seg.split_by_scope([episode], sessions, now=at(10, 0))
        self.assertEqual(len(pieces), 2)
        first, second = sorted(pieces, key=lambda p: p.start)
        self.assertEqual((first.end, first.client_id), (at(9, 5), 'cli-x'))
        self.assertEqual((second.start, second.client_id), (at(9, 5), 'cli-y'))

    def test_session_without_client_key_still_works(self):
        # Sessões antigas no histórico local não têm client_id; .get() preserva
        # compatibilidade sem exigir backfill do SQLite local.
        episode = seg.Episode(at(9, 1), at(9, 5), 'app:code.exe:ws', 'ws - VS Code', [(at(9, 1), at(9, 5))])
        session = {'session_id': 's1', 'project_id': 'proj-a',
                   'started_at': at(9, 0).timestamp(), 'ended_at': at(9, 10).timestamp()}
        pieces = seg.split_by_scope([episode], [session], now=at(10, 0))
        self.assertIsNone(pieces[0].client_id)


class SegmentIdentityStoreTests(unittest.TestCase):
    def test_same_identity_reuses_the_same_id_across_calls(self):
        with tempfile.TemporaryDirectory() as directory:
            store = seg.SegmentIdentityStore(Path(directory) / 'queue.sqlite3')
            try:
                piece = seg.Piece(at(9, 0), at(9, 1), 'app:code.exe:ws', 'ws - VS Code', [], 'proj-a', 'sess-1')
                first = store.id_for('device-1', '2026-10-06', piece)
                extended = piece._replace(end=at(9, 2))
                second = store.id_for('device-1', '2026-10-06', extended)
                self.assertEqual(first, second)
            finally:
                store.close()

    def test_different_identity_gets_a_different_id(self):
        with tempfile.TemporaryDirectory() as directory:
            store = seg.SegmentIdentityStore(Path(directory) / 'queue.sqlite3')
            try:
                piece_a = seg.Piece(at(9, 0), at(9, 1), 'app:code.exe:ws', 'ws - VS Code', [], 'proj-a', 'sess-1')
                piece_b = seg.Piece(at(9, 0), at(9, 1), 'app:code.exe:ws', 'ws - VS Code', [], 'proj-b', 'sess-2')
                self.assertNotEqual(
                    store.id_for('device-1', '2026-10-06', piece_a),
                    store.id_for('device-1', '2026-10-06', piece_b))
            finally:
                store.close()

    def test_identity_survives_reopening_the_store(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'queue.sqlite3'
            store = seg.SegmentIdentityStore(path)
            piece = seg.Piece(at(9, 0), at(9, 1), 'app:code.exe:ws', 'ws - VS Code', [], None, None)
            first = store.id_for('device-1', '2026-10-06', piece)
            store.close()
            reopened = seg.SegmentIdentityStore(path)
            try:
                self.assertEqual(reopened.id_for('device-1', '2026-10-06', piece), first)
            finally:
                reopened.close()

    def test_piece_without_project_is_distinct_from_one_with_project(self):
        # O caso que a chave do plano tentava cobrir com coalesce: nulo e
        # vazio nao podem colidir, senao tempo fora de projeto herdaria o id
        # de tempo dentro dele e o servidor recusaria o lote.
        with tempfile.TemporaryDirectory() as directory:
            store = seg.SegmentIdentityStore(Path(directory) / 'queue.sqlite3')
            try:
                sem = seg.Piece(at(9, 0), at(9, 1), 'app:code.exe:ws', 'ws', [], None, None)
                com = seg.Piece(at(9, 0), at(9, 1), 'app:code.exe:ws', 'ws', [], 'proj-a', 'sess-1')
                self.assertNotEqual(store.id_for('d', '2026-10-06', sem),
                                    store.id_for('d', '2026-10-06', com))
                self.assertEqual(store.id_for('d', '2026-10-06', sem),
                                 store.id_for('d', '2026-10-06', sem))
            finally:
                store.close()

    def test_same_identity_in_another_day_or_device_is_distinct(self):
        with tempfile.TemporaryDirectory() as directory:
            store = seg.SegmentIdentityStore(Path(directory) / 'queue.sqlite3')
            try:
                piece = seg.Piece(at(9, 0), at(9, 1), 'app:code.exe:ws', 'ws', [], 'proj-a', 'sess-1')
                base = store.id_for('device-1', '2026-10-06', piece)
                self.assertNotEqual(base, store.id_for('device-2', '2026-10-06', piece))
                self.assertNotEqual(base, store.id_for('device-1', '2026-10-07', piece))
            finally:
                store.close()


class BuildDayPayloadTests(unittest.TestCase):
    def _preparar(self, path):
        db = sqlite3.connect(path)
        db.execute("""create table native_events(
            id integer primary key,day text,started_at text,ended_at text,
            app text,title blob,state text,active_seconds real,observed_seconds real)""")
        db.execute("""create table browser_events(
            id integer primary key,captured_at text,day text,browser text,
            host text,title blob,event text,event_id text,conv_id text,source_url blob)""")
        db.execute("""insert into native_events values(
            1,'2026-10-06','2026-10-06T09:00:00-03:00',
            '2026-10-06T09:10:00-03:00','Code.exe',?,
            'active',600,600)""", (b'hour-counter - Visual Studio Code',))
        db.commit(); db.close()

    def test_payload_matches_rpc_shape_for_a_fully_scoped_episode(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'queue.sqlite3'
            self._preparar(path)
            identity_store = seg.SegmentIdentityStore(path)
            try:
                scope_segments = [{
                    'session_id': 'sess-1', 'project_id': 'proj-a',
                    'started_at': dt.datetime(2026, 10, 6, 12, 0, tzinfo=dt.timezone.utc).timestamp(),
                    'ended_at': dt.datetime(2026, 10, 6, 12, 20, tzinfo=dt.timezone.utc).timestamp(),
                }]
                captura = dt.datetime(2026, 10, 6, 13, 0, tzinfo=dt.timezone.utc).isoformat()
                segments, _captured = seg.build_day_payload(
                    path, dt.date(2026, 10, 6), lambda value: value, core,
                    scope_segments, identity_store, 'device-1', captured=captura)
                self.assertEqual(len(segments), 1)
                segment = segments[0]
                for field in ('segment_id', 'start_at', 'end_at', 'active_seconds',
                              'context_key', 'context_label', 'project_id', 'scope_session_id'):
                    self.assertIn(field, segment)
                self.assertEqual(segment['project_id'], 'proj-a')
                self.assertEqual(segment['scope_session_id'], 'sess-1')
                self.assertNotIn('active_intervals', segment)  # cheio: omitido

                # Reenviar a mesma evidencia tem de reusar o mesmo segment_id.
                again, _ = seg.build_day_payload(
                    path, dt.date(2026, 10, 6), lambda value: value, core,
                    scope_segments, identity_store, 'device-1', captured=captura)
                self.assertEqual(again[0]['segment_id'], segment['segment_id'])
            finally:
                identity_store.close()

    def test_segment_without_scope_carries_neither_project_nor_session(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'queue.sqlite3'
            self._preparar(path)
            identity_store = seg.SegmentIdentityStore(path)
            try:
                segments, _ = seg.build_day_payload(
                    path, dt.date(2026, 10, 6), lambda value: value, core,
                    [], identity_store, 'device-1',
                    captured=dt.datetime(2026, 10, 6, 13, 0, tzinfo=dt.timezone.utc).isoformat())
                self.assertEqual(len(segments), 1)
                # A regra do servidor: scope_session_id nunca aparece sozinho.
                self.assertNotIn('project_id', segments[0])
                self.assertNotIn('scope_session_id', segments[0])
            finally:
                identity_store.close()

    def test_payload_includes_client_id_when_session_has_one(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'queue.sqlite3'
            self._preparar(path)
            identity_store = seg.SegmentIdentityStore(path)
            try:
                scope_segments = [{
                    'session_id': 'sess-1', 'project_id': 'proj-a', 'client_id': 'cli-x',
                    'started_at': dt.datetime(2026, 10, 6, 12, 0, tzinfo=dt.timezone.utc).timestamp(),
                    'ended_at': dt.datetime(2026, 10, 6, 12, 20, tzinfo=dt.timezone.utc).timestamp(),
                }]
                captura = dt.datetime(2026, 10, 6, 13, 0, tzinfo=dt.timezone.utc).isoformat()
                segments, _ = seg.build_day_payload(
                    path, dt.date(2026, 10, 6), lambda value: value, core,
                    scope_segments, identity_store, 'device-1', captured=captura)
                self.assertEqual(segments[0]['client_id'], 'cli-x')
            finally:
                identity_store.close()


class EndToEndDayTests(unittest.TestCase):
    def test_a_day_split_between_two_projects_and_unscoped_time(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'queue.sqlite3'
            db = sqlite3.connect(path)
            db.execute("""create table native_events(
                id integer primary key,day text,started_at text,ended_at text,
                app text,title blob,state text,active_seconds real,observed_seconds real)""")
            db.execute("""create table browser_events(
                id integer primary key,captured_at text,day text,browser text,
                host text,title blob,event text,event_id text,conv_id text,source_url blob)""")
            # Um episodio continuo de 30 minutos no VS Code, 09:00-09:30 em -03:00.
            db.execute("""insert into native_events values(
                1,'2026-10-06','2026-10-06T09:00:00-03:00',
                '2026-10-06T09:30:00-03:00','Code.exe',?,
                'active',1800,1800)""", (b'hour-counter - Visual Studio Code',))
            db.commit(); db.close()

            clock = {'now': 0.0}
            scope = project_scope.ProjectScope(clock=lambda: clock['now'])
            identity_store = seg.SegmentIdentityStore(path)
            try:
                # O evento esta em -03:00, logo 12:00 UTC: as sessoes precisam
                # ser ancoradas no mesmo instante real, nao no mesmo numero.
                base = dt.datetime(2026, 10, 6, 12, 0, tzinfo=dt.timezone.utc).timestamp()
                bound = project_scope.BoundScope(scope, 'device-1', 'device-1')

                def trabalhar(session_id, ate):
                    # O background renova a cada 30 s. Sem isso a sessao expira
                    # em 90 s e o trecho fica com duracao zero.
                    while clock['now'] < ate:
                        clock['now'] = min(clock['now'] + 30, ate)
                        bound.renew(session_id)

                clock['now'] = base + 600          # 12:10 UTC: abre o projeto A
                a = bound.activate('proj-a', 'doc-1')
                trabalhar(a['session_id'], base + 1200)
                b = bound.activate('proj-b', 'doc-2')   # 12:20 UTC: troca
                trabalhar(b['session_id'], base + 1800) # ate 12:30 UTC
                # Fechar explicitamente: sessao aberta se estenderia ate o
                # relogio real e o resultado dependeria da hora da execucao.
                bound.deactivate(b['session_id'])

                scope_segments = bound.segments(since=0, until=clock['now'])
                segments, _captured = seg.build_day_payload(
                    path, dt.date(2026, 10, 6), lambda value: value, core,
                    scope_segments, identity_store, 'device-1',
                    captured=dt.datetime.fromtimestamp(clock['now'] + 60, dt.timezone.utc).isoformat())

                by_project = {s.get('project_id'): s for s in segments}
                self.assertEqual(set(by_project), {None, 'proj-a', 'proj-b'})
                self.assertAlmostEqual(by_project[None]['active_seconds'], 600, places=2)
                self.assertAlmostEqual(by_project['proj-a']['active_seconds'], 600, places=2)
                self.assertAlmostEqual(by_project['proj-b']['active_seconds'], 600, places=2)
                total = sum(s['active_seconds'] for s in segments)
                self.assertAlmostEqual(total, 1800, places=2)  # nada perdido nem dobrado
                # Sessao e projeto andam juntos; o trecho fora de projeto nao tem nenhum.
                self.assertNotIn('scope_session_id', by_project[None])
                self.assertTrue(by_project['proj-a']['scope_session_id'])
            finally:
                identity_store.close()
                scope.close()


if __name__ == '__main__':
    unittest.main()
