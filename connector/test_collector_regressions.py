import unittest
from unittest.mock import Mock, patch
import native_collector as native
import hour_counter_agent as agent

class RegressionTests(unittest.TestCase):
    def test_lock_screen_is_not_work_even_with_accessible_desktop(self):
        user = Mock()
        user.GetForegroundWindow.return_value = 123
        with patch.object(native, '_APIS', (user, Mock())), patch.object(native, '_desktop_unlocked', return_value=True), patch.object(native, '_process_name', return_value='LockApp.exe'), patch.object(native, '_idle_seconds', return_value=0):
            self.assertEqual(native.observe(), native.Observation('', '', 'locked'))

    def test_idle_after_three_minutes(self):
        user = Mock()
        user.GetForegroundWindow.return_value = 123
        user.GetWindowTextLengthW.return_value = 0
        with patch.object(native, '_APIS', (user, Mock())), patch.object(native, '_desktop_unlocked', return_value=True), patch.object(native, '_process_name', return_value='chatgpt.exe'), patch.object(native, '_idle_seconds', return_value=181):
            self.assertEqual(native.observe().state, 'idle')

    def test_tick_wrap_does_not_make_active_user_idle(self):
        user, kernel = Mock(), Mock()
        def last_input(ptr):
            ptr._obj.dwTime = 0xfffffff0
            return True
        user.GetLastInputInfo.side_effect = last_input
        kernel.GetTickCount64.return_value = 0x1000003d8
        with patch.object(native, '_APIS', (user, kernel)):
            self.assertEqual(native._idle_seconds(), 1)

    def test_report_does_not_call_elapsed_span_valid_coverage(self):
        row=dict(day='2026-09-24',native_coverage_seconds=7200,activitywatch_seconds=60,native_seconds=60,difference_seconds=0,equivalence_percent=100,details={'native_states':{'active':60}})
        report=agent.build_comparison_report([row])
        self.assertIn('AMOSTRA INICIAL',report)
        self.assertIn('Tempo efetivamente observado: 1min',report)
        self.assertIn('Tempo sem observação contabilizada: 1h 59min',report)


    def test_existing_lockapp_event_is_reclassified(self):
        import datetime as dt
        from pathlib import Path
        import sqlite3
        import tempfile
        with tempfile.TemporaryDirectory() as directory:
            path=Path(directory)/'queue.sqlite3'
            db=sqlite3.connect(path)
            db.execute("""create table native_events(
              id integer primary key autoincrement,day text,started_at text,
              ended_at text,app text,title blob,state text,
              active_seconds real,observed_seconds real)""")
            db.execute("""insert into native_events(
              day,started_at,ended_at,app,title,state,active_seconds,observed_seconds)
              values('2026-09-24','2026-09-24T10:00:00+00:00',
              '2026-09-24T10:05:00+00:00','LockApp.exe',x'','active',300,300)""")
            db.commit();db.close()
            store=native.NativeStore(path,lambda value:value,lambda value:value)
            row=store.db.execute(
                "select state,active_seconds from native_events").fetchone()
            store.close()
            self.assertEqual(row,('locked',0.0))


    def test_idle_transition_rewinds_provisional_active_time(self):
        import datetime as dt
        from pathlib import Path
        import tempfile
        with tempfile.TemporaryDirectory() as directory:
            store=native.NativeStore(
                Path(directory)/'queue.sqlite3',
                lambda value:value,lambda value:value)
            start=dt.datetime(2026,9,25,10,0).astimezone()
            active=native.Observation('terminal.exe','Terminal','active')
            for elapsed in range(0,183,2):
                store.record(active,start+dt.timedelta(seconds=elapsed),elapsed)
            store.record(
                native.Observation('','','idle',180),
                start+dt.timedelta(seconds=184),184)
            total,_,_=store.native_summary(start.date())
            states=store.state_summary(start.date())
            store.close()
            self.assertLessEqual(total,5)
            self.assertGreaterEqual(states.get('idle',0),175)

if __name__ == '__main__': unittest.main()
