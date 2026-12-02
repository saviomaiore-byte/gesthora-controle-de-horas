import base64
import datetime as dt
import hashlib
import json
import tempfile
import unittest
from pathlib import Path
import device_authorization as da
import hour_counter as core

class DeviceAuthorizationTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.now=1000
        self.revoked=False
        self.network_failed=False
        self.sent=[]
        self.auth=self.make()

    def request(self,name,body):
        if self.network_failed: raise core.SafeError('rede indisponivel')
        if self.revoked: return {'ok':False,'state':'revoked'}
        if name=='activate_capture_device':
            return {'ok':True,'state':'active','credential_id':'credential','user_id':'user','device_id':'device'}
        if name=='capture_device_heartbeat': return {'ok':True,'state':'active','user_id':'user','device_id':'device'}
        self.sent.append(body)
        return {'ok':True,'result': 1 if name=='ingest_device_activity_day' else {}}

    def make(self):
        return da.DeviceAuthorization(Path(self.tmp.name),lambda b:b'protected:'+b,lambda b:b.removeprefix(b'protected:'),self.request,lambda:self.now)

    def test_prepare_exposes_hash_only_and_reuses_attempt(self):
        first=self.auth.prepare('user','device')
        self.assertNotIn('secret',first)
        self.assertEqual(first,self.auth.prepare('user','device'))
        stored=json.loads(self.auth.path.read_bytes().removeprefix(b'protected:'))
        self.assertEqual(len(base64.urlsafe_b64decode(stored['secret']+'=')),32)
        self.assertEqual(first['secret_hash'],hashlib.sha256(stored['secret'].encode()).hexdigest())
        with self.assertRaises(core.SafeError): self.auth.prepare('other','device')

    def activate(self):
        attempt=self.auth.prepare('user','device')
        self.auth.activate(attempt['attempt_id'])

    def test_persists_session_without_browser_and_does_not_lose_queue_on_network_error(self):
        self.activate()
        self.now+=7200
        session=self.make().load_session()
        self.assertEqual(session.user_id,'user')
        self.assertEqual(session.sync('device',dt.date(2026,10,8),'stamp',[]),1)
        self.network_failed=True
        with self.assertRaises(core.SafeError): session.heartbeat()
        self.assertTrue(self.auth.path.exists())

    def test_revocation_survives_restart_and_erases_secret(self):
        self.activate(); self.revoked=True
        with self.assertRaises(core.SafeError): self.auth.load_session().heartbeat()
        self.assertNotIn(b'"secret"',self.auth.path.read_bytes())
        with self.assertRaises(core.SafeError): self.make().load_session()
        with self.assertRaises(core.SafeError): self.make().prepare('other','device')

    def test_activation_can_retry_after_response_loss(self):
        attempt=self.auth.prepare('user','device');self.network_failed=True
        with self.assertRaises(core.SafeError): self.auth.activate(attempt['attempt_id'])
        self.network_failed=False
        self.assertEqual(self.make().activate(attempt['attempt_id'])['state'],'active')

    def test_expired_attempt_is_replaced_but_still_bound_to_same_account(self):
        first=self.auth.prepare('user','device');self.now+=301
        self.auth.request=lambda name,body:dict(ok=False,state='expired')
        self.assertNotEqual(first['attempt_id'],self.auth.prepare('user','device')['attempt_id'])

    def test_lost_activation_response_is_recovered_even_after_local_expiry(self):
        first=self.auth.prepare('user','device');self.now+=301
        recovered=self.auth.prepare('user','device')
        self.assertEqual(first['attempt_id'],recovered['attempt_id'])
        self.assertEqual(self.auth.status()['state'],'active')

    def test_expired_attempt_is_preserved_until_server_can_be_checked(self):
        first=self.auth.prepare('user','device');self.now+=301;self.network_failed=True
        with self.assertRaises(core.SafeError):self.auth.prepare('user','device')
        self.assertEqual(self.auth._read()['attempt_id'],first['attempt_id'])

    def test_corrupt_state_never_silently_rebinds(self):
        self.auth.path.write_bytes(b'not-json')
        with self.assertRaises(core.SafeError): self.auth.prepare('user','device')

    def test_incomplete_active_state_fails_closed(self):
        self.auth._write(dict(user_id='user', device_id='device', state='active'))
        with self.assertRaises(core.SafeError): self.auth.load_session()

    def test_wrong_device_is_not_sent(self):
        self.activate()
        with self.assertRaises(core.SafeError): self.auth.load_session().sync('other',dt.date.today(),'stamp',[])
        self.assertEqual(self.sent,[])

    def test_url_uploads_use_device_credentials_and_reject_other_devices(self):
        from unittest import mock
        self.activate()
        session = self.auth.load_session()
        rows = [{'segment_id': 'segment', 'source_url': 'https://example.com/work'}]
        with mock.patch.object(self.auth, 'request', wraps=self.auth.request) as request:
            session.sync_segment_urls('device', 'stamp', rows)
            name, body = request.call_args.args
            self.assertEqual(name, 'ingest_device_activity_segment_urls')
            self.assertEqual(body['p_rows'], rows)
            self.assertEqual(body['p_credential'], 'credential')
            self.assertIn('p_secret', body)
            session.sync_daily_urls('device', dt.date(2026, 10, 22), 'stamp', [])
            name, body = request.call_args.args
            self.assertEqual(name, 'ingest_device_activity_daily_urls')
            self.assertEqual(body['p_day'], '2026-10-22')
            request.reset_mock()
            with self.assertRaises(core.SafeError):
                session.sync_segment_urls('other', 'stamp', rows)
            with self.assertRaises(core.SafeError):
                session.sync_daily_urls('other', dt.date.today(), 'stamp', [])
            request.assert_not_called()
        self.revoked = True
        with self.assertRaises(core.SafeError):
            session.sync_segment_urls('device', 'stamp', rows)
        self.assertEqual(self.auth.status()['state'], 'revoked')

    def test_descriptions_use_device_credentials_and_reject_other_devices(self):
        from unittest import mock
        self.activate()
        session = self.auth.load_session()
        reply = {'ok': True, 'result': {'saved': 1, 'registered_until': {}}}
        with mock.patch.object(self.auth, 'request', return_value=reply) as request:
            result = session.sync_descriptions('device', dt.date(2026, 11, 24), 'stamp', [{'x': 1}])
            name, body = request.call_args.args
            self.assertEqual(name, 'ingest_device_activity_descriptions')
            self.assertEqual((body['p_day'], body['p_generated_at'], body['p_rows']),
                             ('2026-11-24', 'stamp', [{'x': 1}]))
            self.assertIn('p_secret', body)
            self.assertEqual(result, reply['result'])
            request.reset_mock()
            with self.assertRaises(core.SafeError):
                session.sync_descriptions('other', dt.date(2026, 11, 24), 'stamp', [])
            request.assert_not_called()

    def test_last_sync_only_changes_after_acknowledged_upload(self):
        self.activate()
        session=self.auth.load_session()
        session.heartbeat()
        self.assertIsNone(self.auth.status().get('last_sync_at'))
        session.sync('device',dt.date.today(),'stamp',[])
        stamp=self.auth.status().get('last_sync_at')
        self.assertIsNotNone(stamp)
        self.now+=300; self.network_failed=True
        with self.assertRaises(core.SafeError):session.sync('device',dt.date.today(),'stamp',[])
        self.assertEqual(self.make().status().get('last_sync_at'),stamp)

class AgentDeviceIntegrationTests(unittest.TestCase):
    def test_revoked_device_prevents_legacy_fallback(self):
        import hour_counter_agent as agent
        from unittest import mock
        with tempfile.TemporaryDirectory() as folder:
            with mock.patch.object(agent,'STATE_DIR',Path(folder)):
                auth=agent.get_device_authorization()
                with mock.patch.object(auth,'protect',lambda x:x), mock.patch.object(auth,'unprotect',lambda x:x):
                    auth.prepare('user','device');auth.mark_revoked()
                    with self.assertRaises(core.SafeError): agent.load_sync_session()

if __name__=='__main__':unittest.main()

