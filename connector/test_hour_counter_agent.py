import base64
import contextlib
import datetime as dt
from pathlib import Path
import tempfile
import time
import unittest
from unittest import mock

import hour_counter as core
import hour_counter_agent as agent
import project_scope



class ScopeProviderTests(unittest.TestCase):
    def test_provider_returns_bound_scope_for_fixed_device(self):
        scope = project_scope.ProjectScope()
        self.addCleanup(scope.close)
        provider = agent.make_scope_provider(scope, 'device-123')
        bound = provider()
        estado = bound.activate('projeto-a', 'doc-1')
        self.assertEqual(estado['state'], 'active')
        # Uma segunda chamada precisa enxergar a mesma sessão aberta: o provedor
        # cria um BoundScope novo, mas sempre sobre a mesma conta/dispositivo.
        self.assertEqual(provider().status()['session_id'], estado['session_id'])

class AgentSecurityTests(unittest.TestCase):
    def test_dpapi_round_trip(self):
        secret = b'refresh-token-test-value'
        encrypted = agent.protect(secret)
        self.assertNotEqual(encrypted, secret)
        self.assertNotIn(secret, encrypted)
        self.assertEqual(agent.unprotect(encrypted), secret)

    def test_saved_session_is_encrypted_and_reloadable(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            with mock.patch.multiple(
                    agent,
                    STATE_DIR=root,
                    SESSION_PATH=root / 'session.bin',
                    STATUS_PATH=root / 'status.json',
                    LOG_PATH=root / 'agent.log'):
                session = agent.AgentSession.__new__(agent.AgentSession)
                session.headers = {'apikey': core.PUBLIC_KEY}
                session.set_session({
                    'access_token': 'access-test',
                    'refresh_token': 'refresh-test',
                    'expires_in': 3600,
                    'user': {'id': 'session-owner-test'},
                })
                raw = (root / 'session.bin').read_bytes()
                self.assertNotIn(b'access-test', raw)
                self.assertNotIn(b'refresh-test', raw)
                restored = agent.AgentSession.load()
                self.assertEqual(restored.access, 'access-test')
                self.assertEqual(restored.refresh, 'refresh-test')
                self.assertEqual(restored.user_id, 'session-owner-test')


class AgentPairingTests(unittest.TestCase):
    def test_pairing_requires_same_supabase_user(self):
        session = mock.Mock(access='agent-access', expires=9999999999)
        with mock.patch.object(agent.AgentSession, 'load', return_value=session), \
             mock.patch.object(core, 'request',
                               side_effect=[{'id': 'user-a'}, {'id': 'user-a'}]) as request:
            self.assertTrue(agent.same_account_access_token('browser-access'))
            self.assertEqual(request.call_count, 2)
            self.assertIn('/auth/v1/user', request.call_args_list[0].args[0])
        with mock.patch.object(agent.AgentSession, 'load', return_value=session), \
             mock.patch.object(core, 'request',
                               side_effect=[{'id': 'user-a'}, {'id': 'user-b'}]):
            self.assertFalse(agent.same_account_access_token('other-access'))

class AgentInstallTests(unittest.TestCase):
    def test_frozen_installer_launches_its_copied_executable(self):
        target = Path(r'C:\HourCounter\HourCounter-Windows.exe')
        with mock.patch.object(agent.sys, 'frozen', True, create=True):
            self.assertEqual(agent.launch_command(target),
                             [str(target), 'run'])

    def test_reinstall_identical_exe_does_not_overwrite_running_file(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / 'download.exe'
            installed = root / 'installed.exe'
            source.write_bytes(b'same-agent')
            installed.write_bytes(b'same-agent')
            with mock.patch.object(agent.shutil, 'copy2') as copy, \
                 mock.patch.object(agent.os, 'replace') as replace:
                agent.install_executable(source, installed)
            copy.assert_not_called()
            replace.assert_not_called()
            self.assertEqual(installed.read_bytes(), b'same-agent')
    def test_frozen_install_copies_exe_and_registers_startup(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / 'download.exe'
            source.write_bytes(b'one-file-agent')
            installed = root / 'state' / 'app' / 'HourCounter-Windows.exe'
            startup = root / 'Startup' / 'HourCounterAgent.vbs'
            with (
                mock.patch.object(agent.sys, 'frozen', True, create=True),
                mock.patch.object(agent.sys, 'executable', str(source)),
                mock.patch.multiple(
                    agent, SESSION_PATH=root / 'state' / 'session.bin',
                    APP_DIR=installed.parent, STARTUP_PATH=startup,
                    STOP_PATH=root / 'state' / 'supervisor.stop'),
                mock.patch('builtins.input', side_effect=AssertionError('login prompt')) as prompt,
                mock.patch.object(agent.AgentSession, 'login') as login,
                mock.patch.object(agent, 'stop_running_agent'),
                mock.patch.object(agent.socket, 'create_connection',
                                  side_effect=OSError),
                mock.patch.object(agent.subprocess, 'Popen') as process,
                mock.patch.object(agent, 'wait_for_agent_ready', return_value=True) as ready,
                mock.patch.object(agent, 'safe_status'),
            ):
                agent.install()
            self.assertEqual(installed.read_bytes(), b'one-file-agent')
            self.assertIn('HourCounter-Windows.exe', startup.read_text())
            self.assertIn('supervise', startup.read_text())
            self.assertEqual(process.call_args.args[0],
                             [str(installed), 'supervise'])
            prompt.assert_not_called()
            login.assert_not_called()
            ready.assert_called_once_with(process.return_value)

    def test_legacy_agent_is_stopped_only_when_command_matches(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / 'HourCounterPilot'
            root.mkdir()
            pid_path = root / 'agent.pid'
            pid_path.write_text('12345', encoding='ascii')
            expected = str(root / 'app' / 'hour_counter_agent.py')
            with mock.patch.object(agent, 'LEGACY_STATE_DIR', root), \
                 mock.patch.object(agent.subprocess, 'run',
                                   side_effect=[
                                       mock.Mock(returncode=0, stdout=f'pythonw.exe "{expected}" run'),
                                       mock.Mock(returncode=0, stdout='')]) as run:
                agent.stop_legacy_agent()
            self.assertEqual(run.call_count, 2)
            self.assertEqual(run.call_args_list[1].args[0],
                             ['taskkill', '/PID', '12345', '/F'])
            self.assertFalse(pid_path.exists())

            pid_path.write_text('12345', encoding='ascii')
            with mock.patch.object(agent, 'LEGACY_STATE_DIR', root), \
                 mock.patch.object(agent.subprocess, 'run',
                                   return_value=mock.Mock(
                                       returncode=0,
                                       stdout='pythonw.exe other_program.py run')) as run:
                agent.stop_legacy_agent()
            run.assert_called_once()
            self.assertTrue(pid_path.exists())
    def test_agent_startup_check_detects_running_listener(self):
        process = mock.Mock()
        process.poll.return_value = None
        with mock.patch.object(agent.socket, 'create_connection') as connection:
            self.assertTrue(agent.wait_for_agent_ready(process))
        connection.assert_called_once_with(('127.0.0.1', 5601), timeout=0.5)

    def test_agent_startup_check_detects_early_exit(self):
        process = mock.Mock()
        process.poll.return_value = 1
        with mock.patch.object(agent.socket, 'create_connection') as connection:
            self.assertFalse(agent.wait_for_agent_ready(process))
        connection.assert_not_called()


class BrowserAuthorizationTests(unittest.TestCase):
    def test_extension_cannot_replace_native_device_owner(self):
        with tempfile.TemporaryDirectory() as directory:
            root=Path(directory)
            with (
                mock.patch.multiple(agent, STATE_DIR=root, SESSION_PATH=root/'session', BROWSER_ACCESS_PATH=root/'browser'),
                mock.patch.object(agent, 'protect', side_effect=lambda value:value),
                mock.patch.object(agent, 'unprotect', side_effect=lambda value:value),
                mock.patch.object(agent, 'safe_status'),
                mock.patch.object(agent.core, 'request', return_value={'id':'user-b'}),
            ):
                agent.get_device_authorization().prepare('user-a','device')
                result=agent.authorize_browser_access_detailed(self.token('user-b'))
                self.assertEqual(result.reason,'account_mismatch')
                self.assertFalse(agent.BROWSER_ACCESS_PATH.exists())

    @staticmethod
    def token(user_id):
        payload = base64.urlsafe_b64encode(
            ('{"sub":"' + user_id + '","exp":' + str(int(time.time()) + 3600) + '}')
            .encode('utf-8')).decode('ascii').rstrip('=')
        return 'header.' + payload + '.signature'

    def test_browser_login_authorizes_agent_once_and_rejects_other_account(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            session_path = root / 'browser-access.bin'
            with (
                mock.patch.multiple(agent, STATE_DIR=root,
                                    SESSION_PATH=root / 'old-session.bin',
                                    BROWSER_ACCESS_PATH=session_path),
                mock.patch.object(agent, 'protect', side_effect=lambda value: value),
                mock.patch.object(agent, 'unprotect', side_effect=lambda value: value),
                mock.patch.object(agent, 'safe_status'),
                mock.patch.object(agent.core, 'request',
                                  side_effect=[{'id': 'user-a'}, {'id': 'user-b'}]),
            ):
                self.assertTrue(agent.authorize_browser_access(self.token('user-a')))
                saved = session_path.read_text(encoding='utf-8')
                self.assertIn('user-a', saved)
                self.assertFalse(agent.authorize_browser_access(self.token('user-b')))
                self.assertEqual(session_path.read_text(encoding='utf-8'), saved)
                self.assertEqual(agent.load_sync_session().user_id, 'user-a')
            agent.SYNC_NOW.clear()

    def test_expired_or_invalid_browser_login_is_rejected(self):
        with mock.patch.object(agent.core, 'request', return_value={'id': 'user-a'}):
            self.assertFalse(agent.authorize_browser_access('invalid-token'))

    # Task 5: authorize_browser_access_detailed() returns (success, reason)
    # so the local HTTP endpoint can report a specific cause instead of a
    # generic 403. The plain authorize_browser_access() keeps returning a
    # bool for backward compatibility with callers above.

    def test_detailed_missing_token_reason(self):
        result = agent.authorize_browser_access_detailed('')
        self.assertFalse(result.success)
        self.assertEqual(result.reason, 'missing_token')

    def test_detailed_invalid_token_reason_when_user_lookup_fails(self):
        with mock.patch.object(agent.core, 'request', return_value={}):
            result = agent.authorize_browser_access_detailed(self.token('user-a'))
        self.assertFalse(result.success)
        self.assertEqual(result.reason, 'invalid_token')

    def test_detailed_expired_token_reason(self):
        expired = base64.urlsafe_b64encode(
            ('{"sub":"user-a","exp":' + str(int(time.time()) - 10) + '}')
            .encode('utf-8')).decode('ascii').rstrip('=')
        expired_token = 'header.' + expired + '.signature'
        with mock.patch.object(agent.core, 'request', return_value={'id': 'user-a'}):
            result = agent.authorize_browser_access_detailed(expired_token)
        self.assertFalse(result.success)
        self.assertEqual(result.reason, 'expired_token')

    def test_detailed_account_mismatch_reason(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            session_path = root / 'browser-access.bin'
            with (
                mock.patch.multiple(agent, STATE_DIR=root,
                                    SESSION_PATH=root / 'old-session.bin',
                                    BROWSER_ACCESS_PATH=session_path),
                mock.patch.object(agent, 'protect', side_effect=lambda value: value),
                mock.patch.object(agent, 'unprotect', side_effect=lambda value: value),
                mock.patch.object(agent, 'safe_status'),
                mock.patch.object(agent.core, 'request',
                                  side_effect=[{'id': 'user-a'}, {'id': 'user-b'}]),
            ):
                first = agent.authorize_browser_access_detailed(self.token('user-a'))
                self.assertTrue(first.success)
                second = agent.authorize_browser_access_detailed(self.token('user-b'))
                self.assertFalse(second.success)
                self.assertEqual(second.reason, 'account_mismatch')
            agent.SYNC_NOW.clear()

    def test_detailed_success_reason_is_none(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            session_path = root / 'browser-access.bin'
            with (
                mock.patch.multiple(agent, STATE_DIR=root,
                                    SESSION_PATH=root / 'old-session.bin',
                                    BROWSER_ACCESS_PATH=session_path),
                mock.patch.object(agent, 'protect', side_effect=lambda value: value),
                mock.patch.object(agent, 'unprotect', side_effect=lambda value: value),
                mock.patch.object(agent, 'safe_status'),
                mock.patch.object(agent.core, 'request', return_value={'id': 'user-a'}),
            ):
                result = agent.authorize_browser_access_detailed(self.token('user-a'))
                self.assertTrue(result.success)
                self.assertIsNone(result.reason)
            agent.SYNC_NOW.clear()

    def test_detailed_network_error_reason(self):
        with mock.patch.object(agent.core, 'request',
                               side_effect=agent.core.SafeError('fora do ar')):
            result = agent.authorize_browser_access_detailed(self.token('user-a'))
        self.assertFalse(result.success)
        self.assertEqual(result.reason, 'network_error')

    def test_plain_authorize_still_returns_bool(self):
        # Backward compatibility: existing callers get a plain bool
        with mock.patch.object(agent.core, 'request', return_value={}):
            result = agent.authorize_browser_access(self.token('user-a'))
        self.assertIs(result, False)

    def test_run_agent_wires_detailed_authorization_into_local_server(self):
        # Regression test: run_agent() must pass authorize_browser_access_detailed
        # (not the plain boolean authorize_browser_access) as account_matches,
        # otherwise /v1/pair never receives a 'reason' and the structured
        # protocol silently degrades back to a bare {'ok': False}.
        # Found live: curl against a running agent returned {"ok":false}
        # with no 'reason' field despite Task 5's implementation.
        class StopLoop(BaseException):
            # Must not subclass Exception: the agent's inner polling loop
            # catches bare Exception around native.observe(), so a regular
            # Exception here would be swallowed and loop forever instead
            # of escaping to the test.
            pass

        with (
            mock.patch.object(agent, 'atomic_write'),
            mock.patch.object(agent.socket, 'gethostname', return_value='test-host'),
            mock.patch.object(agent, 'safe_status'),
            mock.patch.object(agent, 'log'),
            mock.patch.object(agent.native, 'NativeStore'),
            mock.patch.object(agent.browser, 'BrowserStore'),
            mock.patch.object(agent.browser, 'load_or_create_token', return_value='token'),
            mock.patch.object(agent.browser, 'start_server') as start_server,
            mock.patch.object(agent.project_scope, 'ProjectScope'),
            mock.patch.object(agent.web_agent_api, 'make_web_handler') as web_handler,
            mock.patch.object(agent.native, 'observe', side_effect=StopLoop),
        ):
            with self.assertRaises(StopLoop):
                agent.run_agent()
            self.assertEqual(
                start_server.call_args.kwargs['account_matches'],
                agent.authorize_browser_access_detailed)
            start_server.call_args.kwargs['handler_wrapper'](object())
            self.assertIs(web_handler.call_args.kwargs['sync_state_provider'], agent.local_sync_state)


class AgentQueueTests(unittest.TestCase):
    def test_queue_encrypts_payload_and_replaces_same_day(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'queue.sqlite3'
            queue = agent.OfflineQueue(path)
            # Dentro da janela de 7 dias do servidor; lotes mais antigos são descartados.
            day = dt.date.today() - dt.timedelta(days=1)
            queue.enqueue('device', day, 'first', [
                {'context_label': 'segredo-inicial', 'active_seconds': 10}])
            queue.enqueue('device', day, 'latest', [
                {'context_label': 'segredo-atual', 'active_seconds': 20}])
            self.assertEqual(queue.pending_count(), 1)
            raw = path.read_bytes()
            self.assertNotIn(b'segredo-inicial', raw)
            self.assertNotIn(b'segredo-atual', raw)
            session = mock.Mock()
            session.sync.return_value = 1
            synchronized, failed = queue.flush(session)
            self.assertEqual(synchronized, 1)
            self.assertEqual(failed, [])
            self.assertEqual(queue.pending_count(), 0)
            self.assertEqual(session.sync.call_args.args[2], 'latest')
            self.assertEqual(
                session.sync.call_args.args[3][0]['context_label'],
                'segredo-atual')
            queue.close()

    def test_failed_upload_stays_in_queue_for_retry(self):
        with tempfile.TemporaryDirectory() as directory:
            queue = agent.OfflineQueue(Path(directory) / 'queue.sqlite3')
            queue.enqueue('device', dt.date.today() - dt.timedelta(days=1), 'captured',
                          [{'active_seconds': 10}])
            session = mock.Mock()
            session.sync.side_effect = core.SafeError('sem internet')
            synchronized, failed = queue.flush(session)
            self.assertEqual(synchronized, 0)
            self.assertEqual(len(failed), 1)
            self.assertEqual(queue.pending_count(), 1)
            attempts = queue.db.execute(
                'select attempts from sync_batches').fetchone()[0]
            self.assertEqual(attempts, 1)
            queue.close()

    # O servidor recusa captured_at com mais de 1 hora ("Coleta expirada").
    # Reenviar o horário original deixava o lote preso para sempre (2026-11-18).
    def _flush_one(self, day, captured):
        with tempfile.TemporaryDirectory() as directory:
            queue = agent.OfflineQueue(Path(directory) / 'queue.sqlite3')
            queue.enqueue('device', day, captured, [{'active_seconds': 10}])
            session = mock.Mock()
            session.sync.return_value = 1
            with mock.patch.object(agent, 'log') as log:
                result = queue.flush(session)
            pending = queue.pending_count()
            queue.close()
            return session, result, pending, log

    def test_stale_capture_of_past_day_is_resent_with_fresh_timestamp(self):
        old = (dt.datetime.now(dt.timezone.utc) - dt.timedelta(hours=2)).isoformat()
        session, (synchronized, failed), pending, _ = self._flush_one(
            dt.date.today() - dt.timedelta(days=3), old)
        sent = session.sync.call_args.args[2]
        self.assertNotEqual(sent, old)
        age = dt.datetime.now(dt.timezone.utc) - dt.datetime.fromisoformat(sent)
        self.assertLess(age, dt.timedelta(minutes=1))
        self.assertEqual((synchronized, failed, pending), (1, [], 0))

    def test_recent_capture_of_past_day_keeps_original_timestamp(self):
        recent = (dt.datetime.now(dt.timezone.utc) - dt.timedelta(minutes=5)).isoformat()
        session, *_ = self._flush_one(dt.date.today() - dt.timedelta(days=1), recent)
        self.assertEqual(session.sync.call_args.args[2], recent)

    def test_stale_capture_of_today_keeps_original_timestamp(self):
        # Hoje é recoletado a cada ciclo; um lote antigo de hoje não pode
        # ganhar horário novo e sobrescrever uma coleta mais recente.
        old = (dt.datetime.now(dt.timezone.utc) - dt.timedelta(hours=2)).isoformat()
        session, *_ = self._flush_one(dt.date.today(), old)
        self.assertEqual(session.sync.call_args.args[2], old)

    def test_batch_outside_server_window_is_dropped_and_logged(self):
        old = (dt.datetime.now(dt.timezone.utc) - dt.timedelta(days=8)).isoformat()
        session, (synchronized, failed), pending, log = self._flush_one(
            dt.date.today() - dt.timedelta(days=8), old)
        session.sync.assert_not_called()
        self.assertEqual((synchronized, failed, pending), (0, [], 0))
        self.assertIn('7 dias', log.call_args.args[0])


class DescriptionSyncTests(unittest.TestCase):
    DAY = dt.date(2026, 11, 23)

    def setUp(self):
        agent._descriptions.clear()
        self.addCleanup(agent._descriptions.clear)
        self.session = mock.Mock(spec=agent.device_authorization.DeviceSession)
        self.session.sync_descriptions.return_value = {'saved': 1, 'registered_until': {}}
        self.seconds = 600
        self.lines = []
        for patcher in (mock.patch.object(agent.native_official, 'iter_pieces', side_effect=self.iter_pieces),
                        mock.patch.object(agent, 'log', side_effect=self.lines.append),
                        mock.patch.object(agent, '_evidence_for', return_value=lambda *a: None)):
            patcher.start()
            self.addCleanup(patcher.stop)

    def iter_pieces(self, path, day, unprotect, core_module, title_sink=None, **_):
        start = dt.datetime(2026, 11, 23, 9, tzinfo=dt.timezone.utc)
        title_sink(start, start + dt.timedelta(seconds=self.seconds), self.seconds,
                   'site:portal.test', 'Portal', 'Edge', '', 'TituloConfidencial')
        return [], '', 0

    def run_at(self, now, days=None):
        agent.sync_descriptions(self.session, 'device', days or [self.DAY], now)

    def sent(self):
        return [call.args[3] for call in self.session.sync_descriptions.call_args_list]

    def test_runs_at_most_every_ten_minutes(self):
        self.run_at(1000)
        self.run_at(1000 + 599)
        self.assertEqual(len(self.sent()), 1)
        self.run_at(1000 + 600)
        self.assertEqual(len(self.sent()), 2)

    def test_first_run_is_immediate_even_right_after_boot(self):
        self.run_at(1)
        self.assertEqual(len(self.sent()), 1)

    def test_unchanged_batch_is_not_resent_only_probed(self):
        self.run_at(0)
        self.run_at(600)
        self.assertEqual(len(self.sent()[0]), 1)
        self.assertEqual(self.sent()[1], [])

    def test_changed_batch_is_sent(self):
        self.run_at(0)
        self.seconds = 900
        self.run_at(600)
        self.assertEqual(self.sent()[1][0]['active_seconds'], 900)

    def test_new_registration_regenerates_exactly_once(self):
        cut = '2026-11-23T09:01:40+00:00'
        self.session.sync_descriptions.return_value = {'saved': 0, 'registered_until': {'site:portal.test': cut}}
        self.run_at(0)
        self.assertEqual(len(self.sent()), 2)
        self.assertEqual(self.sent()[1][0]['covered_from'], cut)
        stamps = [c.args[2] for c in self.session.sync_descriptions.call_args_list]
        self.assertGreaterEqual(stamps[1], stamps[0])
        self.run_at(600)
        self.assertEqual(len(self.sent()), 3)
        self.assertEqual(self.sent()[2], [])

    def test_returned_record_is_noticed_without_new_activity(self):
        self.session.sync_descriptions.return_value = {
            'saved': 0, 'registered_until': {'site:portal.test': '2026-11-23T09:01:40+00:00'}}
        self.run_at(0)
        self.session.sync_descriptions.return_value = {'saved': 1, 'registered_until': {}}
        self.run_at(600)
        self.assertIsNone(self.sent()[-1][0]['covered_from'])

    def test_failed_upload_is_sent_again_next_time(self):
        self.session.sync_descriptions.side_effect = core.SafeError('sem rede')
        self.run_at(0)
        self.session.sync_descriptions.side_effect = None
        self.run_at(600)
        self.assertEqual(len(self.sent()[1]), 1)

    def test_failures_never_escape_and_log_no_titles(self):
        for error in (core.SafeError('Falha HTTP 404'), ValueError('TituloConfidencial')):
            agent._descriptions.clear()
            self.session.sync_descriptions.side_effect = error
            self.run_at(0)
        self.assertEqual(len(self.lines), 2)
        self.assertNotIn('TituloConfidencial', ' '.join(self.lines))

    def test_one_bad_day_does_not_block_the_other(self):
        self.session.sync_descriptions.side_effect = [
            core.SafeError('x'), {'saved': 1, 'registered_until': {}}]
        self.run_at(0, [self.DAY, self.DAY + dt.timedelta(days=1)])
        self.assertEqual(len(self.sent()), 2)

    def test_legacy_session_and_no_v1_day_are_ignored(self):
        agent.sync_descriptions(mock.Mock(spec=['sync']), 'device', [self.DAY], 0)
        agent.sync_descriptions(self.session, 'device', [], 0)
        self.session.sync_descriptions.assert_not_called()


class EvidenceGlueTests(unittest.TestCase):
    T0 = dt.datetime(2026, 11, 23, 9, tzinfo=dt.timezone.utc)
    T1 = T0 + dt.timedelta(hours=1)
    # Rótulo como o agente o produz de verdade para a pasta "05 - GestHora".
    LABEL = core.workspace_context('Code.exe', 'x.tsx - 05 - GestHora - Visual Studio Code')[1]

    def setUp(self):
        we = agent.work_evidence
        self.mocks = {}
        for name, value in (('workspace_paths', {'gesthora': r'I:\proj', '05 - gesthora': r'I:\proj'}),
                            ('git_evidence', we.GitEvidence(['feat: redesign x'], ['supabase/migrations/1.sql'],
                                                            ['src/HomeContent.tsx'])),
                            ('folder_changes', ['a.py']),
                            ('load_names', {'src/HomeContent.tsx': 'tela Início'}),
                            ('migration_sentences', {'supabase/migrations/1.sql': 'Cria equipamentos.'}),
                            ('recent_index', [('a.xlsx', self.T0 + dt.timedelta(minutes=5),
                                               self.T0 + dt.timedelta(minutes=10))])):
            patcher = mock.patch.object(we, name, return_value=value)
            self.mocks[name] = patcher.start()
            self.addCleanup(patcher.stop)
        self.provider = agent._evidence_for('ws', 'recent')

    def test_code_context_uses_git(self):
        self.assertEqual(self.LABEL, 'GestHora - Visual Studio Code')
        found = self.provider('app:code.exe:abc', self.LABEL, self.T0, self.T1)
        self.assertEqual(found, agent.description_builder.Evidence(
            'GestHora', ['redesign x'], 'tela Início', 'Cria equipamentos.', {}))
        self.mocks['git_evidence'].assert_called_once_with(r'I:\proj', self.T0, self.T1)
        self.mocks['folder_changes'].assert_not_called()
        self.mocks['workspace_paths'].assert_called_once_with('ws')

    def test_code_context_without_git_scans_folder(self):
        self.mocks['git_evidence'].return_value = None
        found = self.provider('app:code.exe:abc', self.LABEL, self.T0, self.T1)
        self.mocks['folder_changes'].assert_called_once_with(r'I:\proj', self.T0, self.T1)
        self.assertEqual((found.commits, found.changed), ([], '1 parte do sistema'))

    def test_nothing_done_returns_none(self):
        self.mocks['git_evidence'].return_value = agent.work_evidence.GitEvidence([], [], [])
        self.assertIsNone(self.provider('app:code.exe:abc', self.LABEL, self.T0, self.T1))

    def test_unknown_folder_returns_none(self):
        self.assertIsNone(self.provider('app:code.exe:abc', 'Outro - Visual Studio Code', self.T0, self.T1))
        self.mocks['git_evidence'].assert_not_called()

    def test_other_context_uses_recent_files(self):
        found = self.provider('app:excel.exe:1', 'Excel', self.T0, self.T1)
        self.assertEqual(found.files, {'a.xlsx': 'Salvou'})
        self.assertIsNone(self.provider('app:excel.exe:1', 'Excel', self.T1, self.T1))

    def test_recent_shortcuts_are_read_once_per_cycle(self):
        for n in range(3):
            self.provider(f'site:s{n}.test', 'S', self.T0, self.T1 + dt.timedelta(minutes=n))
        self.assertEqual(self.mocks['recent_index'].call_count, 1)

    def test_sensitive_item_drops_only_itself(self):
        self.mocks['git_evidence'].return_value = agent.work_evidence.GitEvidence(
            [], [], ['src/HomeContent.tsx', 'src/senha.ts', 'supabase/migrations/1.sql',
                     'supabase/migrations/2.sql'])
        self.mocks['load_names'].return_value = {'src/HomeContent.tsx': 'tela Início',
                                                 'src/senha.ts': 'verificação de senhas vazadas'}
        self.mocks['migration_sentences'].return_value = {'supabase/migrations/1.sql': 'Troca a senha do x.',
                                                          'supabase/migrations/2.sql': 'Cria equipamentos.'}
        found = self.provider('app:code.exe:abc', self.LABEL, self.T0, self.T1)
        self.assertEqual(found.changed, 'tela Início')
        self.assertEqual(found.database, 'Cria equipamentos e 1 mudança no banco de dados.')

    def test_cycle_time_budget(self):
        provider = agent._evidence_for('ws', 'recent', budget=0)
        self.assertIsNone(provider('app:code.exe:abc', self.LABEL, self.T0, self.T1))
        self.assertIsNone(provider('app:excel.exe:1', 'Excel', self.T0, self.T1))
        self.mocks['git_evidence'].assert_not_called()
        self.mocks['recent_index'].assert_not_called()

    def test_same_period_is_collected_once(self):
        for _ in range(3):
            self.provider('app:code.exe:abc', self.LABEL, self.T0, self.T1)
        self.assertEqual(self.mocks['git_evidence'].call_count, 1)

    def test_errors_become_none(self):
        self.mocks['load_names'].side_effect = RuntimeError('x')
        self.assertIsNone(self.provider('app:code.exe:abc', self.LABEL, self.T0, self.T1))

    def test_describe_day_passes_evidence(self):
        provider = object()
        session = mock.Mock(spec=agent.device_authorization.DeviceSession)
        session.sync_descriptions.return_value = {'registered_until': {}}
        with mock.patch.object(agent.native_official, 'iter_pieces'), \
             mock.patch.object(agent, '_evidence_for', return_value=provider), \
             mock.patch.object(agent.description_builder, 'build', return_value=[]) as build:
            agent._describe_day(session, 'device', dt.date(2026, 11, 23))
        self.assertIs(build.call_args.args[2], provider)


class AgentDescriptionCycleTests(unittest.TestCase):
    def cycle(self, v2):
        session = mock.Mock()
        session.sync.return_value = 1
        session.sync_segments_v2.return_value = {'accepted': True}
        session.close_completed_months.return_value = {}
        scope = mock.Mock()
        scope.segments.return_value = [{'session_id': 's', 'project_id': 'p',
                                        'started_at': 0.0, 'ended_at': None}] if v2 else []
        rows = [{'minute_start': 'x', 'active_seconds': 1}]
        with contextlib.ExitStack() as stack:
            directory = stack.enter_context(tempfile.TemporaryDirectory())
            use = lambda *args, **kw: stack.enter_context(mock.patch.object(*args, **kw))
            use(agent, 'QUEUE_PATH', Path(directory) / 'queue.sqlite3')
            use(agent.native_official, 'collect', return_value=(rows, 'captured', 0))
            use(agent.activity_segments, 'build_day_payload',
                return_value=([{'segment_id': 'x'}], 'captured'))
            use(agent.socket, 'create_connection', side_effect=OSError())
            use(agent.core, 'device_id', return_value='device')
            use(agent, 'protect', side_effect=lambda value: value)
            use(agent, 'unprotect', side_effect=lambda value: value)
            use(agent, 'safe_status')
            use(agent, 'log')
            descriptions = use(agent, 'sync_descriptions')
            agent.sync_days(session, 'PC', scope)
        return descriptions.call_args.args[2]

    def test_v1_days_are_described(self):
        today = dt.datetime.now().astimezone().date()
        self.assertEqual(self.cycle(False), [today - dt.timedelta(days=1), today])

    def test_v2_days_are_left_out(self):
        self.assertEqual(self.cycle(True), [])


class AgentSyncTests(unittest.TestCase):
    def test_first_ever_sync_registers_device_before_attempting_v2(self):
        session = mock.Mock()
        session.sync.return_value = 0
        session.sync_segments_v2.return_value = {'accepted': True}
        session.close_completed_months.return_value = {'archived_months': 0}
        scope = mock.Mock()
        scope.segments.return_value = [{
            'session_id': 'sess-1', 'project_id': 'proj-a',
            'started_at': 0.0, 'ended_at': None}]
        with tempfile.TemporaryDirectory() as directory,              mock.patch.object(agent, 'QUEUE_PATH', Path(directory) / 'queue.sqlite3'),              mock.patch.object(agent.native_official, 'collect',
                               return_value=([], 'captured', 0)),              mock.patch.object(agent.activity_segments, 'build_day_payload',
                               return_value=([{'segment_id': 'x'}], 'captured')),              mock.patch.object(agent.socket, 'create_connection',
                               side_effect=OSError('sem ActivityWatch')),              mock.patch.object(agent.core, 'device_id', return_value='device'),              mock.patch.object(agent, 'protect', side_effect=lambda value: value),              mock.patch.object(agent, 'unprotect', side_effect=lambda value: value),              mock.patch.object(agent, 'safe_status'),              mock.patch.object(agent, 'log'):
            agent.sync_days(session, 'COMPUTADOR', scope)
            # O V2 nao registra o dispositivo; a sonda V1 de lote vazio faz isso.
            session.sync.assert_called_once_with('device', mock.ANY, mock.ANY, [])
            self.assertTrue(agent.device_registered_path().exists())
            session.sync.reset_mock()
            agent.sync_days(session, 'COMPUTADOR', scope)
            session.sync.assert_not_called()

    def test_v1_url_sync_failure_does_not_requeue_successful_capture(self):
        with tempfile.TemporaryDirectory() as directory:
            queue = agent.OfflineQueue(Path(directory) / 'queue.sqlite3')
            day = dt.date.today() - dt.timedelta(days=1)
            queue.enqueue('device', day, 'captured', [{
                'minute_start': '2026-10-12T10:00:00-03:00',
                'active_seconds': 60, 'context_key': 'site:example.com',
                'context_label': 'Example Dashboard', 'app': 'Edge',
                'project_hint': 'A classificar',
                'source_url': 'https://example.com/dashboard'}])
            session = mock.Mock()
            session.sync.return_value = 1
            session.sync_daily_urls.side_effect = core.SafeError('RPC de URL indisponível')
            with mock.patch.object(agent, 'log'):
                synchronized, failed = queue.flush(session)
            self.assertEqual(synchronized, 1)
            self.assertEqual(failed, [])
            self.assertEqual(queue.pending_count(), 0)
            session.sync_daily_urls.assert_called_once()
            queue.close()

    def test_v2_url_sync_failure_does_not_fail_capture_cycle(self):
        session = mock.Mock()
        session.sync_segments_v2.return_value = {
            'accepted': True, 'segments_received': 1, 'accounted_seconds': 60}
        session.sync_segment_urls.side_effect = core.SafeError('RPC de URL indisponível')
        session.close_completed_months.return_value = {'archived_months': 0}
        scope = mock.Mock()
        scope.segments.return_value = [{
            'session_id': 'sess-1', 'project_id': 'proj-a',
            'started_at': 0.0, 'ended_at': None}]
        with tempfile.TemporaryDirectory() as directory, \
             mock.patch.object(agent, 'QUEUE_PATH', Path(directory) / 'queue.sqlite3'), \
             mock.patch.object(agent.native_official, 'collect', return_value=([], 'captured', 0)), \
             mock.patch.object(agent.activity_segments, 'build_day_payload',
                               return_value=([{'segment_id': 'segment-1',
                                               'source_url': 'https://example.com/work'}], 'captured')), \
             mock.patch.object(agent.socket, 'create_connection', side_effect=OSError('sem ActivityWatch')), \
             mock.patch.object(agent.core, 'device_id', return_value='device'), \
             mock.patch.object(agent, 'protect', side_effect=lambda value: value), \
             mock.patch.object(agent, 'unprotect', side_effect=lambda value: value), \
             mock.patch.object(agent, 'safe_status') as status, \
             mock.patch.object(agent, 'log'):
            agent.sync_days(session, 'COMPUTADOR', scope)
        session.sync_segments_v2.assert_called()
        session.sync_segment_urls.assert_called()
        self.assertEqual(status.call_args.args[0], 'online')
    def test_day_with_scope_history_uses_v2_and_skips_v1_for_that_day(self):
        session = mock.Mock()
        session.sync_segments_v2.return_value = {
            'accepted': True, 'segments_received': 1, 'accounted_seconds': 600}
        session.close_completed_months.return_value = {'archived_months': 0}
        scope = mock.Mock()
        scope.segments.return_value = [{
            'session_id': 'sess-1', 'project_id': 'proj-a',
            'started_at': 0.0, 'ended_at': None}]
        with tempfile.TemporaryDirectory() as directory,              mock.patch.object(agent, 'QUEUE_PATH', Path(directory) / 'queue.sqlite3'),              mock.patch.object(agent.native_official, 'collect',
                               return_value=([], 'captured', 0)),              mock.patch.object(agent.activity_segments, 'build_day_payload',
                               return_value=([{'segment_id': 'x'}], 'captured')),              mock.patch.object(agent.socket, 'create_connection',
                               side_effect=OSError('sem ActivityWatch')),              mock.patch.object(agent.core, 'device_id', return_value='device'),              mock.patch.object(agent, 'protect', side_effect=lambda value: value),              mock.patch.object(agent, 'unprotect', side_effect=lambda value: value),              mock.patch.object(agent, 'safe_status'),              mock.patch.object(agent, 'log'):
            agent.sync_days(session, 'COMPUTADOR', scope)
        session.sync_segments_v2.assert_called()
        # A sonda de registro usa lote vazio; nenhum dia pode ir por V1.
        for chamada in session.sync.call_args_list:
            self.assertEqual(chamada.args[3], [])

    def test_scope_lookup_failure_does_not_break_v1_days(self):
        session = mock.Mock()
        session.sync.return_value = 1
        session.close_completed_months.return_value = {'archived_months': 0}
        scope = mock.Mock()
        scope.segments.return_value = []
        rows = [{'active_seconds': 10}]
        with tempfile.TemporaryDirectory() as directory,              mock.patch.object(agent, 'QUEUE_PATH', Path(directory) / 'queue.sqlite3'),              mock.patch.object(agent.native_official, 'collect',
                               return_value=(rows, 'captured', 120)),              mock.patch.object(agent.socket, 'create_connection',
                               side_effect=OSError('sem ActivityWatch')),              mock.patch.object(agent.core, 'device_id', return_value='device'),              mock.patch.object(agent, 'protect', side_effect=lambda value: value),              mock.patch.object(agent, 'unprotect', side_effect=lambda value: value),              mock.patch.object(agent, 'safe_status'),              mock.patch.object(agent, 'log'):
            agent.sync_days(session, 'COMPUTADOR', scope)
        session.sync_segments_v2.assert_not_called()

    def test_v2_rejection_surfaces_as_safe_error_not_an_unhandled_crash(self):
        # Quando os dois dias sao recusados, sync_days levanta SafeError e quem
        # transforma isso em status 'pending' e o laco do run_agent. O que nao
        # pode acontecer e vazar uma excecao inesperada.
        session = mock.Mock()
        session.sync_segments_v2.side_effect = core.SafeError(
            'Dia ja contabilizado pela captura V1')
        session.close_completed_months.return_value = {'archived_months': 0}
        scope = mock.Mock()
        scope.segments.return_value = [{
            'session_id': 'sess-1', 'project_id': 'proj-a',
            'started_at': 0.0, 'ended_at': None}]
        with tempfile.TemporaryDirectory() as directory,              mock.patch.object(agent, 'QUEUE_PATH', Path(directory) / 'queue.sqlite3'),              mock.patch.object(agent.native_official, 'collect',
                               return_value=([], 'captured', 0)),              mock.patch.object(agent.activity_segments, 'build_day_payload',
                               return_value=([{'segment_id': 'x'}], 'captured')),              mock.patch.object(agent.socket, 'create_connection',
                               side_effect=OSError('sem ActivityWatch')),              mock.patch.object(agent.core, 'device_id', return_value='device'),              mock.patch.object(agent, 'protect', side_effect=lambda value: value),              mock.patch.object(agent, 'unprotect', side_effect=lambda value: value),              mock.patch.object(agent, 'safe_status'),              mock.patch.object(agent, 'log'):
            with self.assertRaises(core.SafeError) as erro:
                agent.sync_days(session, 'COMPUTADOR', scope)
        self.assertIn('Dia ja contabilizado', str(erro.exception))

    def test_a_rejected_v2_day_does_not_drop_the_other_day(self):
        # Foco de revisao do plano: um dia permanentemente recusado nao pode
        # impedir o outro dia, que nao tem conflito, de ser sincronizado.
        session = mock.Mock()
        session.sync_segments_v2.side_effect = core.SafeError(
            'Dia ja contabilizado pela captura V1')
        session.sync.return_value = 1
        session.close_completed_months.return_value = {'archived_months': 0}
        scope = mock.Mock()
        # Primeiro dia tem sessao de projeto (vai para V2 e sera recusado);
        # o segundo nao tem, entao segue pelo caminho V1 normal.
        scope.segments.side_effect = [
            [{'session_id': 'sess-1', 'project_id': 'proj-a',
              'started_at': 0.0, 'ended_at': None}],
            [],
        ]
        with tempfile.TemporaryDirectory() as directory,              mock.patch.object(agent, 'QUEUE_PATH', Path(directory) / 'queue.sqlite3'),              mock.patch.object(agent.native_official, 'collect',
                               return_value=([{'active_seconds': 10}], 'captured', 120)),              mock.patch.object(agent.activity_segments, 'build_day_payload',
                               return_value=([{'segment_id': 'x'}], 'captured')),              mock.patch.object(agent.socket, 'create_connection',
                               side_effect=OSError('sem ActivityWatch')),              mock.patch.object(agent.core, 'device_id', return_value='device'),              mock.patch.object(agent, 'protect', side_effect=lambda value: value),              mock.patch.object(agent, 'unprotect', side_effect=lambda value: value),              mock.patch.object(agent, 'safe_status') as status,              mock.patch.object(agent, 'log'):
            agent.sync_days(session, 'COMPUTADOR', scope)
        # O dia sem conflito foi enfileirado e sincronizado, apesar da recusa.
        session.sync.assert_called()
        self.assertIn(status.call_args.args[0], ('online', 'pending'))


class GapProviderTests(unittest.TestCase):
    def test_native_today_syncs_without_activitywatch(self):
        session = mock.Mock()
        session.sync.return_value = 2
        session.close_completed_months.return_value = {
            'archived_months': 0, 'deleted_daily_rows': 0}
        rows = [{'active_seconds': 10}]
        with tempfile.TemporaryDirectory() as directory, \
             mock.patch.object(agent, 'QUEUE_PATH',
                               Path(directory) / 'queue.sqlite3'), \
             mock.patch.object(agent.native_official, 'collect',
                               side_effect=[([], 'captured', 0),
                                            (rows, 'captured', 120)]), \
             mock.patch.object(agent.socket, 'create_connection',
                               side_effect=OSError('sem ActivityWatch')), \
             mock.patch.object(agent.core, 'collect') as old_collector, \
             mock.patch.object(agent.core, 'device_id',
                               return_value='device'), \
             mock.patch.object(agent, 'protect',
                               side_effect=lambda value: value[::-1]), \
             mock.patch.object(agent, 'unprotect',
                               side_effect=lambda value: value[::-1]), \
             mock.patch.object(agent, 'safe_status') as status, \
             mock.patch.object(agent, 'log'):
            agent.sync_days(session, 'COMPUTADOR')
        session.sync.assert_called_once()
        old_collector.assert_not_called()
        session.close_completed_months.assert_called_once_with()
        status.assert_called_once()
        self.assertEqual(status.call_args.args[0], 'online')
        self.assertIn('1 coleta(s) pendente(s)', status.call_args.args[1])

    def test_activitywatch_never_replaces_empty_native_day(self):
        session = mock.Mock()
        with tempfile.TemporaryDirectory() as directory, \
             mock.patch.object(agent, 'QUEUE_PATH',
                               Path(directory) / 'queue.sqlite3'), \
             mock.patch.object(agent.native_official, 'collect',
                               return_value=([], 'captured', 0)), \
             mock.patch.object(agent.socket, 'create_connection'), \
             mock.patch.object(agent.core, 'collect',
                               return_value=([{'active_seconds': 3600}], 'captured')), \
             mock.patch.object(agent.core, 'device_id', return_value='device'), \
             mock.patch.object(agent, 'protect', side_effect=lambda value: value), \
             mock.patch.object(agent, 'unprotect', side_effect=lambda value: value), \
             mock.patch.object(agent, 'log'), \
             mock.patch.object(agent, 'safe_status'):
            with self.assertRaises(core.SafeError):
                agent.sync_days(session, 'PC')
        session.sync.assert_not_called()

    def test_offline_batch_is_sent_on_next_cycle(self):
        session = mock.Mock()
        session.sync.side_effect = [
            core.SafeError('sem internet'),
            core.SafeError('sem internet')]
        session.close_completed_months.return_value = {
            'archived_months': 0, 'deleted_daily_rows': 0}
        rows = [{'active_seconds': 10}]
        with tempfile.TemporaryDirectory() as directory, \
             mock.patch.object(agent, 'QUEUE_PATH',
                               Path(directory) / 'queue.sqlite3'), \
             mock.patch.object(agent, 'NATIVE_OFFICIAL_START_DAY',
                               dt.date.min), \
             mock.patch.object(agent.native_official, 'collect',
                               return_value=(rows, 'captured', 1900)), \
             mock.patch.object(agent.socket, 'create_connection',
                               side_effect=OSError('sem ActivityWatch')), \
             mock.patch.object(agent.core, 'collect') as old_collector, \
             mock.patch.object(agent.core, 'device_id',
                               return_value='device'), \
             mock.patch.object(agent, 'protect',
                               side_effect=lambda value: value[::-1]), \
             mock.patch.object(agent, 'unprotect',
                               side_effect=lambda value: value[::-1]), \
             mock.patch.object(agent, 'safe_status') as status, \
             mock.patch.object(agent, 'log'):
            agent.sync_days(session, 'COMPUTADOR')
            old_collector.assert_not_called()
            self.assertEqual(status.call_args.args[0], 'pending')
            queue = agent.OfflineQueue(agent.QUEUE_PATH)
            self.assertEqual(queue.pending_count(), 2)
            queue.close()
            session.sync.side_effect = None
            session.sync.return_value = 1
            agent.sync_days(session, 'COMPUTADOR')
            queue = agent.OfflineQueue(agent.QUEUE_PATH)
            self.assertEqual(queue.pending_count(), 0)
            queue.close()

    def test_task_command_uses_background_python(self):
        command = agent.task_command('C:\\HourCounter\\hour_counter_agent.py')
        self.assertIn('pythonw.exe', command.lower())
        self.assertTrue(command.endswith(' run'))


class GapProviderTests(unittest.TestCase):
    def test_multiple_gaps_query_activitywatch_once(self):
        summary = {'observed_seconds': 120, 'active_seconds': 120,
                   'collection_state': 'incomplete', 'gaps': [
                       {'id': 'one', 'started_at': '2026-10-02T10:00:00-03:00',
                        'ended_at': '2026-10-02T10:10:00-03:00', 'seconds': 600,
                        'state': 'unobserved'},
                       {'id': 'two', 'started_at': '2026-10-02T11:00:00-03:00',
                        'ended_at': '2026-10-02T11:10:00-03:00', 'seconds': 600,
                        'state': 'unobserved'}]}
        with mock.patch.object(agent.collection_coverage, 'summarize_day',
                               return_value=summary), \
             mock.patch.object(agent.core, 'device_id', return_value='device'), \
             mock.patch.object(agent.core, 'collect',
                               return_value=([], 'captured')) as collect:
            agent.local_gap_summary('2026-10-02')
        self.assertEqual(collect.call_count, 1)


class ComparisonReportTests(unittest.TestCase):
    def test_report_lists_state_and_largest_app_difference(self):
        report = agent.build_comparison_report([{
            'day': '2026-09-24',
            'activitywatch_seconds': 1800,
            'native_seconds': 1740,
            'difference_seconds': -60,
            'equivalence_percent': 96.7,
            'native_coverage_seconds': 3600,
            'compared_at': '2026-09-24T12:00:00+00:00',
            'details': {
                'activitywatch_apps': {'code': 1200, 'edge': 600},
                'native_apps': {'code': 1180, 'edge': 560},
                'native_states': {'active': 1740, 'idle': 120},
                'browser_comparison': {
                    'activitywatch_sites': {'example.com': 600},
                    'extension_sites': {'example.com': 570},
                    'activitywatch_seconds': 600,
                    'extension_seconds': 570,
                    'difference_seconds': -30,
                    'equivalence_percent': 95,
                    'event_count': 20,
                },
            },
        }])
        self.assertIn('AMOSTRA DISPONÍVEL', report)
        self.assertIn('Inativo: 2min', report)
        self.assertIn('edge', report)
        self.assertIn('96.7%', report)
        self.assertIn('Comparação do navegador por domínio', report)
        self.assertIn('example.com', report)
        self.assertIn('Eventos locais analisados: 20', report)


class DirectLoginTests(unittest.TestCase):
    """login_cli(): direct email/password login bypassing the browser
    extension, for when the extension isn't installed/approved yet.
    Reuses AgentSession.login(), which already existed but had no caller."""

    def test_calls_agent_session_login_with_entered_credentials(self):
        with (
            mock.patch('builtins.input', return_value='user@example.com'),
            mock.patch.object(agent.getpass, 'getpass', return_value='secret123'),
            mock.patch.object(agent.AgentSession, 'login') as login,
        ):
            agent.login_cli()
        login.assert_called_once_with('user@example.com', 'secret123')

    def test_strips_whitespace_from_email(self):
        with (
            mock.patch('builtins.input', return_value='  user@example.com  '),
            mock.patch.object(agent.getpass, 'getpass', return_value='secret123'),
            mock.patch.object(agent.AgentSession, 'login') as login,
        ):
            agent.login_cli()
        login.assert_called_once_with('user@example.com', 'secret123')

    def test_rejects_empty_email_without_calling_login(self):
        with (
            mock.patch('builtins.input', return_value=''),
            mock.patch.object(agent.getpass, 'getpass', return_value='secret123'),
            mock.patch.object(agent.AgentSession, 'login') as login,
        ):
            with self.assertRaises(core.SafeError):
                agent.login_cli()
        login.assert_not_called()

    def test_rejects_empty_password_without_calling_login(self):
        with (
            mock.patch('builtins.input', return_value='user@example.com'),
            mock.patch.object(agent.getpass, 'getpass', return_value=''),
            mock.patch.object(agent.AgentSession, 'login') as login,
        ):
            with self.assertRaises(core.SafeError):
                agent.login_cli()
        login.assert_not_called()

    def test_propagates_safe_error_from_supabase_without_swallowing_it(self):
        with (
            mock.patch('builtins.input', return_value='user@example.com'),
            mock.patch.object(agent.getpass, 'getpass', return_value='wrong-password'),
            mock.patch.object(agent.AgentSession, 'login',
                              side_effect=core.SafeError('Falha HTTP 400.')),
        ):
            with self.assertRaises(core.SafeError):
                agent.login_cli()

    def test_main_login_action_invokes_login_cli(self):
        with (
            mock.patch.object(agent, 'login_cli') as login_cli,
            mock.patch.object(agent.sys, 'argv', ['hour_counter_agent.py', 'login']),
        ):
            agent.main()
        login_cli.assert_called_once()


if __name__ == '__main__':
    unittest.main()
