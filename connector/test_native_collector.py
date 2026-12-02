import datetime as dt
from pathlib import Path
import tempfile
import unittest

import native_collector as native


def protect(data):
    return b'encrypted:' + data[::-1]


def unprotect(data):
    return data[len(b'encrypted:'):][::-1]


class NativeStoreTests(unittest.TestCase):
    def test_canonical_site_merges_common_aliases(self):
        self.assertEqual(native.canonical_site('www.Example.com.'), 'example.com')
        self.assertEqual(native.canonical_site('127.0.0.1'), 'localhost')

    def test_records_intervals_without_storing_plain_title(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'queue.sqlite3'
            store = native.NativeStore(path, protect, unprotect)
            first = dt.datetime(2026, 9, 23, 10, 0).astimezone()
            observation = native.Observation(
                'code.exe', 'Projeto confidencial', 'active')
            store.record(observation, first, 100)
            store.record(observation, first + dt.timedelta(seconds=2), 102)
            idle = native.Observation('', '', 'idle')
            store.record(idle, first + dt.timedelta(seconds=4), 104)
            store.record(idle, first + dt.timedelta(seconds=6), 106)
            total, apps, coverage = store.native_summary(first.date())
            self.assertAlmostEqual(total, 2)
            self.assertAlmostEqual(apps['code'], 2)
            self.assertGreaterEqual(coverage, 5.9)
            states = store.state_summary(first.date())
            self.assertAlmostEqual(states['active'], 2)
            self.assertAlmostEqual(states['idle'], 2)
            self.assertNotIn(b'Projeto confidencial', path.read_bytes())
            event_count = store.db.execute(
                'select count(*) from native_events').fetchone()[0]
            self.assertEqual(event_count, 2)
            store.close()

    def test_caps_time_after_suspend_or_collector_pause(self):
        with tempfile.TemporaryDirectory() as directory:
            store = native.NativeStore(
                Path(directory) / 'queue.sqlite3', protect, unprotect)
            now = dt.datetime(2026, 9, 23, 10, 0).astimezone()
            observation = native.Observation('excel.exe', 'Planilha', 'active')
            store.record(observation, now, 10)
            store.record(observation, now + dt.timedelta(minutes=20), 1210)
            total, _, _ = store.native_summary(now.date())
            self.assertEqual(total, native.MAX_SAMPLE_SECONDS)
            store.close()

    def test_pause_splits_same_window_into_distinct_intervals(self):
        with tempfile.TemporaryDirectory() as directory:
            store = native.NativeStore(
                Path(directory) / 'queue.sqlite3', protect, unprotect)
            now = dt.datetime(2026, 10, 2, 10, 0).astimezone()
            observation = native.Observation('code.exe', 'Mesmo título', 'active')
            store.record(observation, now, 10)
            store.record(observation, now + dt.timedelta(seconds=2), 12)
            store.record(observation, now + dt.timedelta(minutes=20), 1210)
            rows = store.db.execute(
                'select started_at,ended_at from native_events order by id'
            ).fetchall()
            store.close()
            self.assertEqual(len(rows), 2)
            self.assertLess(dt.datetime.fromisoformat(rows[0][1]),
                            dt.datetime.fromisoformat(rows[1][0]))
    def test_comparison_does_not_mix_or_upload_sources(self):
        with tempfile.TemporaryDirectory() as directory:
            store = native.NativeStore(
                Path(directory) / 'queue.sqlite3', protect, unprotect)
            now = dt.datetime(2026, 9, 23, 10, 0).astimezone()
            observation = native.Observation('code.exe', 'Código', 'active')
            store.record(observation, now, 0)
            store.record(observation, now + dt.timedelta(seconds=90), 90)
            result = store.compare(now.date(), [
                {'app': 'code.exe', 'active_seconds': 4},
                {'app': 'msedge.exe', 'active_seconds': 1,
                 'context_key': 'site:example.com'},
                {'app': 'old.exe', 'active_seconds': 100,
                 'minute_start': (now - dt.timedelta(hours=2)).isoformat()},
            ], {'seconds': 1, 'sites': {'example.com': 1}, 'events': 2})
            self.assertEqual(result['activitywatch_seconds'], 5)
            browser_result = result['details']['browser_comparison']
            self.assertEqual(browser_result['activitywatch_sites'],
                             {'example.com': 1})
            self.assertEqual(browser_result['equivalence_percent'], 100)
            self.assertEqual(result['native_seconds'],
                             native.MAX_SAMPLE_SECONDS)
            self.assertEqual(len(store.comparisons()), 1)
            store.close()


if __name__ == '__main__':
    unittest.main()
