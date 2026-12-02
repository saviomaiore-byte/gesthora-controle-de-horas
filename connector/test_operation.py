import datetime as dt
from pathlib import Path
import sqlite3
import tempfile
import unittest
from unittest import mock

import hour_counter as core
import hour_counter_agent as agent
import device_authorization
import native_collector as native
import operation

TZ = dt.timezone(dt.timedelta(hours=-3))
T0 = dt.datetime(2026, 11, 25, 10, 0, tzinfo=TZ)


def obs(idle=0.0, state='active'):
    return native.Observation('msedge.exe', 't', state, idle)


def at(seconds):
    return T0 + dt.timedelta(seconds=seconds)


class Base(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.path = Path(self.dir.name) / 'q.sqlite3'
        self.store = operation.OperationStore(self.path)

    def tearDown(self):
        self.store.close()
        self.dir.cleanup()

    def feed(self, samples, start=0):
        """samples: ociosidade (ou Observation) a cada 2 s."""
        for i, s in enumerate(samples):
            o = s if isinstance(s, native.Observation) else obs(s)
            self.store.record(o, at(start + i * 2), start + i * 2)

    def bands(self, day=T0.date()):
        out = {}
        for a, b, band in operation.intervals(self.path, day):
            out[band] = out.get(band, 0) + round(b - a, 3)
        return out


class StoreTests(Base):
    def test_band_limits(self):
        got = [operation.band_of(obs(x)) for x in (0, 14.9, 15, 29.9, 30, 59.9, 60, 179)]
        self.assertEqual(got, [0, 0, 1, 1, 2, 2, 3, 3])
        self.assertEqual([operation.band_of(obs(0, s)) for s in ('idle', 'locked', 'private', 'no_window', 'unsupported')], [None] * 5)
        self.assertEqual(operation.band_of(obs(0, 'passive')), 3)
        self.assertEqual(operation.band_of(obs(3, 'overlap')), 0)

    def test_same_band_extends_one_interval(self):
        self.feed([0] * 31)
        self.assertEqual(self.bands(), {0: 60.0})
        self.assertEqual(self.store.db.execute('select count(*) from native_operation').fetchone()[0], 1)

    def test_reading_moves_through_the_bands(self):
        self.feed([i * 2 for i in range(46)])  # 90 s sem tocar
        self.assertEqual(sum(self.bands().values()), 90.0)
        self.assertEqual(self.bands()[0], 14.0)

    def test_idle_locked_and_gap_do_not_create_time(self):
        self.feed([0, 0, obs(0, 'locked'), 0, 0])
        self.assertEqual(self.bands(), {0: 4.0})
        self.feed([0, 0], start=600)  # PC suspenso entre as amostras
        self.assertEqual(self.bands(), {0: 6.0})

    def test_clock_change_does_not_invent_an_interval(self):
        self.store.record(obs(), at(0), 0)
        self.store.record(obs(), at(3600), 2)
        self.store.record(obs(), at(100), 4)
        self.assertEqual(self.bands(), {})

    def test_midnight_splits_the_day(self):
        base = dt.datetime(2026, 11, 25, 23, 59, 59, tzinfo=TZ)
        self.store.record(obs(), base, 0)
        self.store.record(obs(), base + dt.timedelta(seconds=2), 2)
        self.assertEqual(self.bands(), {})
        self.assertEqual(self.bands(dt.date(2026, 11, 26)), {0: 1.0})

    def test_restart_does_not_bridge_the_stop(self):
        self.feed([0, 0])
        self.store.close()
        self.store = operation.OperationStore(self.path)
        self.feed([0, 0], start=4)
        self.assertEqual(self.bands(), {0: 4.0})

    def test_retention(self):
        self.store.db.execute("insert into native_operation(day,started_at,ended_at,band) values('2020-01-01','a','b',0)")
        self.store.db.commit()
        operation.OperationStore(self.path).close()
        self.assertEqual(self.store.db.execute('select count(*) from native_operation').fetchone()[0], 0)

    def test_old_database_without_the_table(self):
        other = Path(self.dir.name) / 'old.sqlite3'
        sqlite3.connect(other).close()
        self.assertEqual(operation.intervals(other, T0.date()), [])

    def test_overlapping_rows_count_once(self):
        for a, b in ((0, 60), (30, 90)):
            self.store.db.execute('insert into native_operation(day,started_at,ended_at,band) values(?,?,?,0)',
                                  (T0.date().isoformat(), at(a).isoformat(), at(b).isoformat()))
        self.store.db.commit()
        self.assertEqual(self.bands(), {0: 90.0})


class SummaryTests(unittest.TestCase):
    def piece(self, a, b, key='app:excel.exe', url='', seconds=None):
        return (at(a), at(b), (b - a) if seconds is None else seconds, key, 'L', 'P', 'Excel', url)

    def band(self, a, b, n):
        return (at(a).timestamp(), at(b).timestamp(), n)

    def rows(self, pieces, bands, **kw):
        return {(r['context_key'], r['source_url']): (r['measured_seconds'], r['operated_seconds'])
                for r in operation.summarize(pieces, bands, **kw)}

    def test_operating_and_viewing(self):
        got = self.rows([self.piece(0, 120)], [self.band(0, 80, 0), self.band(80, 95, 1), self.band(95, 120, 2)])
        self.assertEqual(got, {('app:excel.exe', ''): (120.0, 95.0)})

    def test_cutoffs_use_the_same_data(self):
        bands = [self.band(0, 10, 0), self.band(10, 30, 1), self.band(30, 60, 2), self.band(60, 100, 3)]
        self.assertEqual([self.rows([self.piece(0, 100)], bands, cutoff=c)[('app:excel.exe', '')][1] for c in (15, 30, 60)], [10, 30, 60])

    def test_each_screen_gets_its_own_share(self):
        k = 'site:app.komunic.net'
        got = self.rows([self.piece(0, 60, k, 'u1'), self.piece(60, 120, k, 'u2')], [self.band(0, 60, 0), self.band(60, 120, 3)])
        self.assertEqual(got, {(k, 'u1'): (60.0, 60.0), (k, 'u2'): (60.0, 0.0)})

    def test_time_before_installation_is_not_viewing(self):
        self.assertEqual(self.rows([self.piece(0, 600)], [self.band(540, 600, 0)]), {('app:excel.exe', ''): (60.0, 60.0)})
        self.assertEqual(self.rows([self.piece(0, 600)], []), {})

    def test_partial_active_time_is_respected(self):
        self.assertEqual(self.rows([self.piece(0, 100, seconds=50)], [self.band(0, 100, 0)]), {('app:excel.exe', ''): (50.0, 50.0)})

    def test_measured_never_exceeds_active(self):
        self.assertEqual(self.rows([self.piece(0, 100, seconds=500)], [self.band(0, 100, 0)]), {('app:excel.exe', ''): (100.0, 100.0)})

    def test_row_limit_keeps_the_largest(self):
        pieces = [self.piece(i * 10, i * 10 + 2 + i % 5, f'site:{i}.com') for i in range(600)]
        rows = operation.summarize(pieces, [self.band(0, 6000, 0)])
        self.assertEqual(len(rows), 500)
        self.assertEqual(rows[0]['measured_seconds'], 6.0)


class AgentTests(unittest.TestCase):
    DAY = dt.date(2026, 11, 25)

    def setUp(self):
        agent._operation.clear()
        self.session = mock.create_autospec(device_authorization.DeviceSession, instance=True)
        self.session.sync_operation.return_value = 1
        self.rows = [{'context_key': 'app:x', 'context_label': 'x', 'source_url': '', 'measured_seconds': 5, 'operated_seconds': 1}]

    def run_sync(self, now, rows=None, session=None):
        with mock.patch.object(agent.native_official, 'iter_pieces', return_value=([], 's', 0)), \
                mock.patch.object(agent.operation, 'intervals', return_value=[]), \
                mock.patch.object(agent.operation, 'summarize', return_value=self.rows if rows is None else rows), \
                mock.patch.object(agent, 'log') as log:
            agent.sync_operation(session or self.session, 'device', [self.DAY], now)
            return log

    def test_sends_only_when_changed_and_every_ten_minutes(self):
        self.run_sync(0); self.run_sync(100); self.run_sync(700)
        self.assertEqual(self.session.sync_operation.call_count, 1)
        self.rows = [dict(self.rows[0], operated_seconds=2)]
        self.run_sync(1400)
        self.assertEqual(self.session.sync_operation.call_count, 2)

    def test_nothing_measured_sends_nothing(self):
        self.run_sync(0, rows=[])
        self.session.sync_operation.assert_not_called()

    def test_failure_never_propagates_and_is_retried(self):
        self.session.sync_operation.side_effect = core.SafeError('404')
        self.run_sync(0)
        self.session.sync_operation.side_effect = ValueError('titulo secreto')
        log = self.run_sync(700)
        self.assertNotIn('secreto', str(log.call_args_list))
        self.session.sync_operation.side_effect = None
        self.run_sync(1400)
        self.assertEqual(self.session.sync_operation.call_count, 3)

    def test_legacy_session_is_ignored(self):
        self.run_sync(0, session=mock.Mock())
        self.session.sync_operation.assert_not_called()


if __name__ == '__main__':
    unittest.main()
