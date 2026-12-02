import datetime as dt
from pathlib import Path
import sqlite3
import tempfile
import unittest

from collection_coverage import summarize_day


class CoverageTests(unittest.TestCase):
    def test_sparse_samples_are_a_gap_not_six_hours_of_coverage(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'queue.sqlite3'
            db = sqlite3.connect(path)
            db.execute('''create table native_events (
                id integer primary key, day text, started_at text, ended_at text,
                app text, title blob, state text, active_seconds real,
                observed_seconds real)''')
            db.executemany('''insert into native_events values
                (?,?,?,?,?,?,?,?,?)''', [
                (1, '2026-10-02', '2026-10-02T10:00:00-03:00',
                 '2026-10-02T10:01:00-03:00', 'code.exe', b'', 'active', 60, 60),
                (2, '2026-10-02', '2026-10-02T16:00:00-03:00',
                 '2026-10-02T16:01:00-03:00', 'code.exe', b'', 'active', 60, 60),
            ])
            db.commit()
            db.close()
            summary = summarize_day(path, dt.date(2026, 10, 2),
                                    dt.datetime.fromisoformat('2026-10-02T16:01:00-03:00'))
            self.assertAlmostEqual(summary['observed_seconds'], 120)
            self.assertAlmostEqual(summary['active_seconds'], 120)
            self.assertEqual(len(summary['gaps']), 1)
            self.assertAlmostEqual(summary['gaps'][0]['seconds'], 5 * 3600 + 59 * 60)
            self.assertEqual(summary['collection_state'], 'incomplete')

    def test_no_history_before_first_sample_and_inactive_is_not_work(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'queue.sqlite3'
            db = sqlite3.connect(path)
            db.execute('''create table native_events (
                id integer primary key, day text, started_at text, ended_at text,
                app text, title blob, state text, active_seconds real,
                observed_seconds real)''')
            db.execute('''insert into native_events values
                (1,'2026-10-02','2026-10-02T12:00:00-03:00',
                 '2026-10-02T12:10:00-03:00','',x'','locked',0,600)''')
            db.commit()
            db.close()
            summary = summarize_day(path, dt.date(2026, 10, 2),
                                    dt.datetime.fromisoformat('2026-10-02T12:10:00-03:00'))
            self.assertEqual(summary['gaps'], [])
            self.assertEqual(summary['active_seconds'], 0)
            self.assertAlmostEqual(summary['observed_seconds'], 600)

    def test_open_gap_keeps_same_id_as_time_advances(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'queue.sqlite3'
            db = sqlite3.connect(path)
            db.execute('''create table native_events (
                id integer primary key, day text, started_at text, ended_at text,
                app text, title blob, state text, active_seconds real,
                observed_seconds real)''')
            db.execute('''insert into native_events values
                (1,'2026-10-02','2026-10-02T10:00:00-03:00',
                 '2026-10-02T10:01:00-03:00','code.exe',x'','active',60,60)''')
            db.commit()
            db.close()
            first = summarize_day(path, dt.date(2026, 10, 2),
                dt.datetime.fromisoformat('2026-10-02T11:00:00-03:00'))
            second = summarize_day(path, dt.date(2026, 10, 2),
                dt.datetime.fromisoformat('2026-10-02T12:00:00-03:00'))
            self.assertEqual(first['gaps'][0]['id'], second['gaps'][0]['id'])

    def test_midnight_is_clipped_and_bad_timestamp_is_ignored(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'queue.sqlite3'
            db = sqlite3.connect(path)
            db.execute('''create table native_events (
                id integer primary key, day text, started_at text, ended_at text,
                app text, title blob, state text, active_seconds real,
                observed_seconds real)''')
            db.executemany('insert into native_events values (?,?,?,?,?,?,?,?,?)', [
                (1,'2026-10-02','2026-10-02T23:59:30-03:00',
                 '2026-10-03T00:00:30-03:00','code.exe',b'','active',60,60),
                (2,'2026-10-02','not-a-date','2026-10-02T15:00:00-03:00',
                 'code.exe',b'','active',99999,99999),
            ])
            db.commit()
            db.close()
            result = summarize_day(path, dt.date(2026, 10, 2),
                dt.datetime.fromisoformat('2026-10-03T00:10:00-03:00'))
            self.assertAlmostEqual(result['observed_seconds'], 30)
            self.assertAlmostEqual(result['active_seconds'], 30)

    def test_historical_day_does_not_claim_completeness_after_last_sample(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'queue.sqlite3'
            db = sqlite3.connect(path)
            db.execute('''create table native_events (
                id integer primary key, day text, started_at text, ended_at text,
                app text, title blob, state text, active_seconds real,
                observed_seconds real)''')
            db.execute('''insert into native_events values
                (1,'2026-10-01','2026-10-01T10:00:00-03:00',
                 '2026-10-01T10:01:00-03:00','code.exe',x'','active',60,60)''')
            db.commit()
            db.close()
            result = summarize_day(path, dt.date(2026, 10, 1),
                dt.datetime.fromisoformat('2026-10-02T09:00:00-03:00'))
            self.assertEqual(result['collection_state'], 'incomplete')
            self.assertEqual(result['gaps'], [])
            self.assertEqual(result['last_observed_at'], '2026-10-01T10:01:00-03:00')

