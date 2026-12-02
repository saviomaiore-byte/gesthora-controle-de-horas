import json
import unittest
import urllib.error
import urllib.request

import browser_collector
from project_scope import BoundScope, ProjectScope


class FakeStore:
    def record(self, *_args, **_kwargs):
        return None


class FakeClock:
    def __init__(self, now=5000.0):
        self.now = now

    def __call__(self):
        return self.now

    def advance(self, seconds):
        self.now += seconds


TOKEN = 'token-local'


class ProjectScopeHttpTests(unittest.TestCase):
    def setUp(self):
        self.clock = FakeClock()
        self.scope = ProjectScope(clock=self.clock)
        self.addCleanup(self.scope.close)
        # A conta nunca vem do corpo da requisição: quem a amarra é o agente.
        self.bound = BoundScope(self.scope, 'conta-real', 'maquina-1')
        self.server = browser_collector.start_server(
            FakeStore(), TOKEN, host='127.0.0.1', port=0,
            scope_provider=lambda: self.bound)
        self.addCleanup(self.server.shutdown)
        self.base = 'http://127.0.0.1:%d' % self.server.server_address[1]

    def post(self, path, body=None, token=TOKEN):
        data = json.dumps(body or {}).encode('utf-8')
        req = urllib.request.Request(self.base + path, data=data, method='POST')
        req.add_header('Content-Type', 'application/json')
        if token is not None:
            req.add_header('X-Hour-Counter-Token', token)
        try:
            with urllib.request.urlopen(req, timeout=5) as resp:
                return resp.status, json.loads(resp.read().decode('utf-8'))
        except urllib.error.HTTPError as err:
            corpo = err.read().decode('utf-8')
            return err.code, json.loads(corpo) if corpo else {}

    def test_status_starts_inactive(self):
        status, corpo = self.post('/v1/project-scope/status')
        self.assertEqual(status, 200)
        self.assertEqual(corpo['state'], 'inactive')
        self.assertEqual(corpo['protocol_version'], 1)

    def test_activate_returns_session_and_agent_start(self):
        status, corpo = self.post('/v1/project-scope/activate',
                                  {'project_id': 'proj-a', 'document_id': 'doc-1'})
        self.assertEqual(status, 200)
        self.assertEqual(corpo['state'], 'active')
        self.assertEqual(corpo['project_id'], 'proj-a')
        self.assertEqual(corpo['started_at'], 5000.0)
        self.assertTrue(corpo['session_id'])

    def test_activate_accepts_optional_client_id(self):
        status, corpo = self.post('/v1/project-scope/activate',
                                  {'project_id': 'proj-a', 'document_id': 'doc-1', 'client_id': 'cli-1'})
        self.assertEqual(status, 200)
        self.assertEqual(corpo['client_id'], 'cli-1')

    def test_activate_without_client_id_keeps_it_null(self):
        status, corpo = self.post('/v1/project-scope/activate',
                                  {'project_id': 'proj-a', 'document_id': 'doc-1'})
        self.assertEqual(status, 200)
        self.assertIsNone(corpo['client_id'])

    def test_rejects_malformed_client_id(self):
        status, _ = self.post('/v1/project-scope/activate',
                              {'project_id': 'proj-a', 'document_id': 'doc-1', 'client_id': '../etc'})
        self.assertEqual(status, 400)

    def test_deactivate_closes_session(self):
        _, ativo = self.post('/v1/project-scope/activate',
                             {'project_id': 'proj-a', 'document_id': 'doc-1'})
        status, corpo = self.post('/v1/project-scope/deactivate',
                                  {'session_id': ativo['session_id']})
        self.assertEqual(status, 200)
        self.assertEqual(corpo['state'], 'inactive')

    def test_renew_keeps_session_alive(self):
        _, ativo = self.post('/v1/project-scope/activate',
                             {'project_id': 'proj-a', 'document_id': 'doc-1'})
        self.clock.advance(60)
        status, corpo = self.post('/v1/project-scope/renew',
                                  {'session_id': ativo['session_id']})
        self.assertEqual(status, 200)
        self.assertEqual(corpo['state'], 'active')
        self.assertEqual(corpo['session_id'], ativo['session_id'])

    def test_requires_local_token(self):
        status, _ = self.post('/v1/project-scope/status', token=None)
        self.assertEqual(status, 401)
        status, _ = self.post('/v1/project-scope/status', token='errado')
        self.assertEqual(status, 401)

    def test_rejects_malformed_identifiers(self):
        status, _ = self.post('/v1/project-scope/activate',
                              {'project_id': '', 'document_id': 'doc-1'})
        self.assertEqual(status, 400)
        status, _ = self.post('/v1/project-scope/activate',
                              {'project_id': 'a' * 200, 'document_id': 'doc-1'})
        self.assertEqual(status, 400)
        status, _ = self.post('/v1/project-scope/activate',
                              {'project_id': '../../etc', 'document_id': 'doc-1'})
        self.assertEqual(status, 400)

    def test_unknown_scope_path_is_not_routed(self):
        status, _ = self.post('/v1/project-scope/qualquer')
        self.assertEqual(status, 404)

    def test_reports_unavailable_without_provider(self):
        servidor = browser_collector.start_server(
            FakeStore(), TOKEN, host='127.0.0.1', port=0)
        self.addCleanup(servidor.shutdown)
        base = 'http://127.0.0.1:%d' % servidor.server_address[1]
        req = urllib.request.Request(base + '/v1/project-scope/status',
                                     data=b'{}', method='POST')
        req.add_header('X-Hour-Counter-Token', TOKEN)
        with self.assertRaises(urllib.error.HTTPError) as ctx:
            urllib.request.urlopen(req, timeout=5)
        self.assertEqual(ctx.exception.code, 503)

    def test_existing_endpoints_still_work(self):
        status, corpo = self.post('/v1/ping')
        self.assertEqual(status, 200)
        self.assertTrue(corpo['ok'])


if __name__ == '__main__':
    unittest.main()
