import datetime as dt
import json
from pathlib import Path
import sqlite3
import tempfile
import unittest
import urllib.error
import urllib.request
import browser_collector as browser

class BrowserCollectorTests(unittest.TestCase):
    def test_normalize_host_removes_sensitive_url_parts(self):
        self.assertEqual(browser.normalize_host('https://www.bing.com/search?q=segredo#resultado'), 'bing.com')

    def test_store_encrypts_title_and_keeps_only_host(self):
        captured = []
        def protect(value):
            captured.append(value)
            return b'ciphertext'
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'queue.sqlite3'
            browser.BrowserStore(path, protect).record(
                'edge', 'https://app.example.com/private?q=1', 'Projeto confidencial')
            db = sqlite3.connect(path)
            try:
                row = db.execute('select browser,host,title from browser_events').fetchone()
            finally:
                db.close()
            self.assertEqual(row, ('edge', 'app.example.com', b'ciphertext'))
            self.assertEqual(captured, [b'Projeto confidencial'])
            self.assertNotIn(b'Projeto confidencial', path.read_bytes())

    def test_record_stores_conv_id_in_clear(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'queue.sqlite3'
            store = browser.BrowserStore(path, lambda value: b'x')
            store.record('edge', 'claude.ai', 'Revisão de contrato',
                         conv_id='a' * 20)
            db = sqlite3.connect(path)
            try:
                row = db.execute('select conv_id from browser_events').fetchone()
            finally:
                db.close()
            self.assertEqual(row, ('a' * 20,))

    def test_record_rejects_malformed_conv_id(self):
        with tempfile.TemporaryDirectory() as directory:
            store = browser.BrowserStore(Path(directory) / 'queue.sqlite3', lambda value: b'x')
            with self.assertRaises(ValueError):
                store.record('edge', 'claude.ai', 'Teste', conv_id='../etc/passwd')

    def test_retried_event_keeps_original_time_without_duplicate(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'queue.sqlite3'
            store = browser.BrowserStore(path, lambda value: b'x')
            captured = dt.datetime.now().astimezone().isoformat()
            event_id = '9bd7dbef-37d3-46c9-9277-b80e5c21b0aa'
            store.record('edge', 'example.com', 'Teste', 'heartbeat',
                         event_id, captured)
            store.record('edge', 'example.com', 'Teste', 'heartbeat',
                         event_id, captured)
            db = sqlite3.connect(path)
            try:
                rows = db.execute(
                    'select event_id,captured_at from browser_events').fetchall()
            finally:
                db.close()
            self.assertEqual(len(rows), 1)
            self.assertEqual(rows[0][0], event_id)
            self.assertEqual(
                dt.datetime.fromisoformat(rows[0][1]),
                dt.datetime.fromisoformat(captured))

    def test_summary_caps_heartbeats_and_requires_active_browser(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'queue.sqlite3'
            store = browser.BrowserStore(path, lambda value: b'x')
            db = sqlite3.connect(path)
            try:
                db.execute("""create table native_events (
                    id integer primary key, day text, started_at text,
                    ended_at text, app text, title blob, state text,
                    active_seconds real, observed_seconds real)""")
                db.execute("""insert into native_events values(
                    1,'2026-09-25','2026-09-25T10:00:00-03:00',
                    '2026-09-25T10:01:00-03:00','msedge.exe',x'',
                    'active',60,60)""")
                db.executemany("""insert into browser_events(
                    captured_at,day,browser,host,title,event)
                    values(?,?,?,?,?,?)""", [
                    ('2026-09-25T10:00:00-03:00','2026-09-25','edge',
                     'example.com',b'x','heartbeat'),
                    ('2026-09-25T10:00:30-03:00','2026-09-25','edge',
                     'docs.example.com',b'x','heartbeat'),
                ])
                db.commit()
            finally:
                db.close()
            result = store.summary(
                dt.date(2026, 9, 25),
                dt.datetime.fromisoformat('2026-09-25T10:01:00-03:00'))
            self.assertEqual(result['events'], 2)
            self.assertAlmostEqual(result['seconds'], 60)
            self.assertAlmostEqual(result['sites']['example.com'], 30)
            self.assertAlmostEqual(result['sites']['docs.example.com'], 30)
            self.assertEqual(result['started_at'], '2026-09-25T10:00:00-03:00')
            self.assertEqual(result['ended_at'], '2026-09-25T10:01:00-03:00')

    def test_local_receiver_requires_token(self):
        self.assertFalse(browser.is_authorized(
            '/v1/browser-event', 'wrong-token', 'correct-token'))
        self.assertFalse(browser.is_authorized(
            '/wrong-path', 'correct-token', 'correct-token'))
        self.assertTrue(browser.is_authorized(
            '/v1/browser-event', 'correct-token', 'correct-token'))

    def test_ping_reports_connected_state(self):
        # Task 5: /v1/ping response includes a 'state' field matching the
        # frontend's ConnectionState contract, so the extension can rely on
        # a structured field instead of inferring state from 'ok' alone.
        with tempfile.TemporaryDirectory() as directory:
            store = browser.BrowserStore(Path(directory) / 'queue.sqlite3',
                                         lambda value: b'x')
            server = browser.start_server(store, 'local-secret', port=0)
            opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
            url = f'http://127.0.0.1:{server.server_port}/v1/ping'
            try:
                request = urllib.request.Request(
                    url, data=b'{}',
                    headers={'X-Hour-Counter-Token': 'local-secret'},
                    method='POST')
                with opener.open(request, timeout=3) as response:
                    body = json.load(response)
                self.assertEqual(body['ok'], True)
                self.assertEqual(body['state'], 'connected')
            finally:
                server.shutdown()
                server.server_close()

    def test_gap_endpoint_requires_pairing_token(self):
        with tempfile.TemporaryDirectory() as directory:
            store = browser.BrowserStore(Path(directory) / 'queue.sqlite3',
                                         lambda value: b'x')
            calls = []
            server = browser.start_server(
                store, 'local-secret', port=0,
                gap_provider=lambda day: calls.append(day) or
                    {'collection_state': 'incomplete', 'gaps': []})
            opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
            url = f'http://127.0.0.1:{server.server_port}/v1/collection-gaps'
            def request(token):
                req = urllib.request.Request(
                    url, data=b'{"day":"2026-10-02"}',
                    headers={'X-Hour-Counter-Token': token,
                             'Content-Type': 'application/json'}, method='POST')
                return opener.open(req, timeout=3)
            try:
                with self.assertRaises(urllib.error.HTTPError) as denied:
                    request('wrong')
                self.assertEqual(denied.exception.code, 401)
                denied.exception.close()
                with request('local-secret') as response:
                    self.assertEqual(json.load(response)['collection_state'],
                                     'incomplete')
                self.assertEqual(calls, ['2026-10-02'])
            finally:
                server.shutdown()
                server.server_close()

    def test_pairing_propagates_structured_reason_on_rejection(self):
        # Task 5: when account_matches returns an object with .success/.reason
        # (e.g. hour_counter_agent.BrowserAuthorization), the 403 response
        # body must include that reason instead of a bare {'ok': False}.
        with tempfile.TemporaryDirectory() as directory:
            store = browser.BrowserStore(Path(directory) / 'queue.sqlite3',
                                         lambda value: b'x')

            class Result:
                def __init__(self, success, reason=None):
                    self.success = success
                    self.reason = reason

            def account_matches(access):
                if access == 'expired-account':
                    return Result(False, 'expired_token')
                if access == 'other-account':
                    return Result(False, 'account_mismatch')
                return Result(access == 'same-account')

            server = browser.start_server(
                store, 'local-secret', port=0, account_matches=account_matches)
            opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
            endpoint = f'http://127.0.0.1:{server.server_port}/v1/pair'
            def pair(access):
                request = urllib.request.Request(
                    endpoint, data=b'{}',
                    headers={'Authorization': 'Bearer ' + access,
                             'Content-Type': 'application/json'},
                    method='POST')
                return opener.open(request, timeout=3)
            try:
                with self.assertRaises(urllib.error.HTTPError) as expired:
                    pair('expired-account')
                self.assertEqual(expired.exception.code, 403)
                body = json.loads(expired.exception.read())
                self.assertEqual(body['reason'], 'expired_token')

                with self.assertRaises(urllib.error.HTTPError) as mismatch:
                    pair('other-account')
                self.assertEqual(mismatch.exception.code, 403)
                body = json.loads(mismatch.exception.read())
                self.assertEqual(body['reason'], 'account_mismatch')

                with pair('same-account') as response:
                    self.assertEqual(json.load(response)['pairing_token'],
                                     'local-secret')
            finally:
                server.shutdown()
                server.server_close()

    def test_pairing_with_plain_boolean_callback_still_works(self):
        # Backward compatibility: a plain bool-returning callback (as used
        # by the existing test above) must keep working without a reason.
        with tempfile.TemporaryDirectory() as directory:
            store = browser.BrowserStore(Path(directory) / 'queue.sqlite3',
                                         lambda value: b'x')
            server = browser.start_server(
                store, 'local-secret', port=0,
                account_matches=lambda access: access == 'same-account')
            opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
            endpoint = f'http://127.0.0.1:{server.server_port}/v1/pair'
            def pair(access):
                request = urllib.request.Request(
                    endpoint, data=b'{}',
                    headers={'Authorization': 'Bearer ' + access,
                             'Content-Type': 'application/json'},
                    method='POST')
                return opener.open(request, timeout=3)
            try:
                with self.assertRaises(urllib.error.HTTPError) as wrong:
                    pair('different-account')
                self.assertEqual(wrong.exception.code, 403)
                body = json.loads(wrong.exception.read())
                self.assertEqual(body['ok'], False)
                self.assertNotIn('reason', body)
            finally:
                server.shutdown()
                server.server_close()

    def test_pairing_uses_authenticated_account_instead_of_manual_code(self):
        with tempfile.TemporaryDirectory() as directory:
            store = browser.BrowserStore(Path(directory) / 'queue.sqlite3',
                                         lambda value: b'x')
            server = browser.start_server(
                store, 'local-secret', port=0,
                account_matches=lambda access: access == 'same-account')
            opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
            endpoint = f'http://127.0.0.1:{server.server_port}/v1/pair'
            def pair(access):
                request = urllib.request.Request(
                    endpoint, data=b'{}',
                    headers={'Authorization': 'Bearer ' + access,
                             'Content-Type': 'application/json'},
                    method='POST')
                return opener.open(request, timeout=3)
            try:
                with self.assertRaises(urllib.error.HTTPError) as wrong:
                    pair('different-account')
                self.assertEqual(wrong.exception.code, 403)
                wrong.exception.close()
                with pair('same-account') as response:
                    self.assertEqual(json.load(response)['pairing_token'],
                                     'local-secret')
            finally:
                server.shutdown()
                server.server_close()

if __name__ == '__main__':
    unittest.main()
