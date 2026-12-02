import datetime as dt
import json
from pathlib import Path
import tempfile
import unittest
import urllib.error
import urllib.request

import browser_collector
import activity_segments
import hour_counter as core
import native_collector as native
import native_official
import passive_activity


def protect(value):
    return b'sealed:' + value[::-1]


def unprotect(value):
    return value[len(b'sealed:'):][::-1]


def media(focused=False):
    return {'browser':'chrome','host':'meet.google.com',
            'title':'Reunião de projeto','source_url':'https://meet.google.com/',
            'kind':'meeting','session_id':'20000000-0000-4000-8000-000000000001',
            'focused':focused}


def insert_overlap(store, start, seconds, foreground, session_id):
    evidence = dict(media(False), session_id=session_id)
    end = start + dt.timedelta(seconds=seconds)
    store.db.execute("""insert into native_events(day,started_at,ended_at,
        app,title,state,active_seconds,observed_seconds,media_data,media_session)
        values(?,?,?,?,?,?,?,?,?,?)""", (
            start.date().isoformat(),start.isoformat(),end.isoformat(),
            'code.exe',protect(foreground.encode()),'overlap',0,seconds,
            protect(json.dumps(evidence).encode()),session_id))
    store.db.commit()


class PassiveActivityTests(unittest.TestCase):
    def test_foreground_media_only_replaces_idle_and_never_doubles_active(self):
        idle = native.Observation('chrome.exe','Meet','idle',300)
        result = passive_activity.arbitrate(idle,[media(True)])
        self.assertEqual(result.state,'passive')
        self.assertEqual(result.media['host'],'meet.google.com')
        active = native.Observation('chrome.exe','Meet','active')
        self.assertEqual(passive_activity.arbitrate(active,[media(True)]).state,'active')
        watching = native.Observation('chrome.exe','Meet','active',5)
        self.assertEqual(passive_activity.arbitrate(watching,[media(True)]).state,'passive')
        self.assertEqual(passive_activity.arbitrate(watching,[], 'passive').state,'idle')
        self.assertEqual(passive_activity.arbitrate(idle,[], 'passive').idle_seconds,0)

    def test_two_monitors_withhold_single_interval_until_choice(self):
        work = native.Observation('Code.exe','Projeto Codex','active')
        result = passive_activity.arbitrate(work,[media(False)])
        self.assertEqual(result.state,'overlap')
        self.assertEqual(result.app,'Code.exe')
        self.assertEqual(result.media['kind'],'meeting')
        self.assertEqual(passive_activity.arbitrate(work,[media(False),media(False)]).state,'active')

    def test_browser_state_stops_at_pause_or_expiry(self):
        with tempfile.TemporaryDirectory() as directory:
            store = browser_collector.BrowserStore(Path(directory)/'events.db',protect,unprotect)
            now = dt.datetime.now().astimezone()
            opts = dict(tab_id=7,window_id=3,window_focused=False,window_visible=True)
            store.record('chrome','meet.google.com','Reunião',captured_at=now.isoformat(),
                         media_kind='meeting',media_session=media()['session_id'],**opts)
            self.assertEqual(len(store.current_media(now)),1)
            self.assertFalse(store.current_media(now+dt.timedelta(seconds=26)))
            store.record('chrome','meet.google.com','Reunião',
                         captured_at=(now+dt.timedelta(seconds=1)).isoformat(),**opts)
            self.assertFalse(store.current_media(now+dt.timedelta(seconds=2)))

    def test_overlap_chosen_once_becomes_one_official_context(self):
        for choice, expected in [('foreground','app:code.exe'),('media','site:meet.google.com')]:
            with self.subTest(choice=choice), tempfile.TemporaryDirectory() as directory:
                path = Path(directory)/'events.db'
                browser_collector.BrowserStore(path,protect,unprotect)
                store = native.NativeStore(path,protect,unprotect)
                start = dt.datetime.now().astimezone()-dt.timedelta(minutes=5)
                overlap = native.Observation('code.exe','Projeto Codex','overlap',media=media(False))
                store.record(overlap,start,100)
                store.record(overlap,start+dt.timedelta(seconds=2),102)
                store.record(native.Observation('code.exe','Projeto Codex','active'),
                             start+dt.timedelta(seconds=4),104)
                day = start.date().isoformat()
                before,_,_ = native_official.iter_pieces(path,start.date(),unprotect,core)
                self.assertEqual(before,[])
                self.assertEqual(store.overlaps(day),[])
                event_id = store.db.execute("""select id from native_events
                    where state='overlap'""").fetchone()[0]
                result = store.choose_overlap(day,event_id,choice)
                self.assertEqual(result['seconds'],2)
                self.assertEqual(store.choose_overlap(day,event_id,choice),result)
                with self.assertRaises(ValueError):
                    store.choose_overlap(day,event_id,
                                         'media' if choice=='foreground' else 'foreground')
                rows,_,_ = native_official.iter_pieces(path,start.date(),unprotect,core)
                self.assertEqual(len(rows),1)
                self.assertTrue(rows[0][3].startswith(expected))
                if choice == 'media':
                    self.assertTrue(rows[0][4].startswith('Reunião ·'))
                self.assertEqual(rows[0][2],2)
                store.close()

    def test_short_media_session_defaults_to_foreground_after_it_ends(self):
        with tempfile.TemporaryDirectory() as directory:
            path=Path(directory)/'events.db'
            browser_collector.BrowserStore(path,protect,unprotect)
            store=native.NativeStore(path,protect,unprotect)
            now=dt.datetime.now().astimezone()
            session=media()['session_id']
            start=now-dt.timedelta(minutes=12)
            insert_overlap(store,start,2,'Bloco de notas',session)
            insert_overlap(store,start+dt.timedelta(seconds=5),55,'GestHora',session)
            insert_overlap(store,start+dt.timedelta(seconds=65),4,'Bloco de notas',session)
            day=start.date().isoformat()
            self.assertEqual(store.overlaps(day,now),[])
            self.assertEqual(store.resolve_short_overlaps({session},now),0)
            self.assertEqual(store.resolve_short_overlaps((),now),3)
            self.assertEqual(store.resolve_short_overlaps((),now),0)
            rows=store.db.execute("""select state,allocation_choice,
                active_seconds from native_events where media_session=?""",
                (session,)).fetchall()
            self.assertEqual(rows,[('active','foreground',2),
                                   ('active','foreground',55),
                                   ('active','foreground',4)])
            pieces,_,_=native_official.iter_pieces(path,start.date(),unprotect,core)
            self.assertEqual(sum(row[2] for row in pieces),61)
            store.close()

    def test_five_minute_session_needs_one_review_even_across_window_changes(self):
        with tempfile.TemporaryDirectory() as directory:
            path=Path(directory)/'events.db'
            browser_collector.BrowserStore(path,protect,unprotect)
            store=native.NativeStore(path,protect,unprotect)
            now=dt.datetime.now().astimezone()
            session=media()['session_id']
            start=now-dt.timedelta(minutes=15)
            insert_overlap(store,start,180,'Editor',session)
            insert_overlap(store,start+dt.timedelta(minutes=5),120,'GestHora',session)
            day=start.date().isoformat()
            self.assertEqual(store.overlaps(day,now,active_sessions={session}),[])
            self.assertEqual(store.resolve_short_overlaps((),now),0)
            pending=store.overlaps(day,now)
            self.assertEqual(len(pending),2)
            self.assertEqual({row['media_session'] for row in pending},{session})
            self.assertEqual(sum(row['seconds'] for row in pending),300)
            store.choose_overlap(day,pending[0]['id'],'media',now)
            self.assertEqual(store.overlaps(day,now),[])
            self.assertEqual(store.resolve_short_overlaps((),now),0)
            self.assertEqual(store.db.execute("""select count(*) from native_events
                where media_session=? and state='passive' and allocation_choice='media'""",
                (session,)).fetchone()[0],2)
            self.assertEqual(store.choose_overlap(day,pending[1]['id'],'media',now)['seconds'],120)
            pieces,_,_=native_official.iter_pieces(path,start.date(),unprotect,core)
            self.assertEqual(sum(row[2] for row in pieces),300)
            store.close()

    def test_idle_rewinds_unassigned_overlap_instead_of_inflating_time(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)/'events.db'
            store = native.NativeStore(path,protect,unprotect)
            start = dt.datetime.now().astimezone()-dt.timedelta(minutes=6)
            overlap = native.Observation('code.exe','Codex','overlap',media=media(False))
            store.record(overlap,start,100)
            for second in range(2,62,2):
                store.record(overlap,start+dt.timedelta(seconds=second),100+second)
            store.record(native.Observation('code.exe','Codex','idle',32),
                         start+dt.timedelta(seconds=62),162)
            row = store.db.execute("""select observed_seconds from native_events
                where state='overlap'""").fetchone()
            self.assertAlmostEqual(row[0],30,places=2)
            store.close()

    def test_meeting_keeps_one_context_when_keyboard_activity_becomes_passive(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)/'events.db'
            browser = browser_collector.BrowserStore(path,protect,unprotect)
            store = native.NativeStore(path,protect,unprotect)
            start = dt.datetime.now().astimezone()-dt.timedelta(minutes=10)
            mid = start+dt.timedelta(minutes=3)
            end = mid+dt.timedelta(minutes=2)
            session = media(True)
            for seconds in range(0,180,30):
                browser.record('chrome','meet.google.com','Reunião de projeto',
                    captured_at=(start+dt.timedelta(seconds=seconds)).isoformat(),
                    source_url='https://meet.google.com/',tab_id=1,window_id=1,
                    media_kind='meeting',media_session=session['session_id'],
                    window_focused=True,window_visible=True)
            store.db.executemany("""insert into native_events(day,started_at,ended_at,
                app,title,state,active_seconds,observed_seconds,media_data,media_session)
                values(?,?,?,?,?,?,?,?,?,?)""",[
                (start.date().isoformat(),start.isoformat(),mid.isoformat(),
                 'chrome.exe',protect(b'Reuniao'),'active',180,180,None,''),
                (start.date().isoformat(),mid.isoformat(),end.isoformat(),
                 'chrome.exe',protect(b'Reuniao'),'passive',120,120,
                 protect(json.dumps(session).encode()),session['session_id'])])
            store.db.commit()
            pieces,_,_ = native_official.iter_pieces(path,start.date(),unprotect,core)
            episodes = activity_segments.build_episodes(pieces)
            self.assertEqual(len(episodes),1,str([(p[3],p[7]) for p in pieces]))
            self.assertEqual(episodes[0].context_key,'site:meet.google.com')
            self.assertTrue(episodes[0].context_label.startswith('Reunião ·'))
            self.assertEqual(sum((b-a).total_seconds() for a,b in episodes[0].active_intervals),300)
            store.close()

    def test_local_review_api_requires_token_and_valid_choice(self):
        with tempfile.TemporaryDirectory() as directory:
            browser = browser_collector.BrowserStore(Path(directory)/'events.db',protect,unprotect)
            calls = []
            server = browser_collector.start_server(browser,'secret',port=0,
                passive_provider=lambda action,payload: calls.append((action,payload)) or {'periods':[]})
            endpoint = f'http://127.0.0.1:{server.server_port}/v1/passive-overlaps'
            opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
            try:
                body = json.dumps({'day':dt.date.today().isoformat()}).encode()
                denied = urllib.request.Request(endpoint,data=body,
                    headers={'X-Hour-Counter-Token':'wrong'},method='POST')
                with self.assertRaises(urllib.error.HTTPError) as error:
                    opener.open(denied,timeout=3)
                self.assertEqual(error.exception.code,401)
                allowed = urllib.request.Request(endpoint,data=body,
                    headers={'X-Hour-Counter-Token':'secret'},method='POST')
                with opener.open(allowed,timeout=3) as response:
                    self.assertEqual(json.load(response),{'periods':[],'ok':True})
                self.assertEqual(calls[0][0],'list')
                invalid = urllib.request.Request(endpoint+'/choose',
                    data=json.dumps({'day':dt.date.today().isoformat(),
                        'id':1,'choice':'both'}).encode(),
                    headers={'X-Hour-Counter-Token':'secret'},method='POST')
                with self.assertRaises(urllib.error.HTTPError) as error:
                    opener.open(invalid,timeout=3)
                self.assertEqual(error.exception.code,400)
            finally:
                server.shutdown()
                server.server_close()


if __name__ == '__main__':
    unittest.main()
