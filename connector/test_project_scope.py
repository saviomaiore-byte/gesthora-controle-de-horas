from pathlib import Path
import sqlite3
import tempfile
import unittest

from project_scope import ProjectScope, RENEWAL_TTL_SECONDS


class FakeClock:
    def __init__(self, now=1000.0):
        self.now = now

    def __call__(self):
        return self.now

    def advance(self, seconds):
        self.now += seconds
        return self.now


class ProjectScopeTests(unittest.TestCase):
    def setUp(self):
        self.clock = FakeClock()
        self.scope = ProjectScope(clock=self.clock)
        self.addCleanup(self.scope.close)

    def test_starts_inactive(self):
        self.assertEqual(self.scope.status('conta', 'maquina')['state'], 'inactive')

    def test_activation_opens_session_from_agent_clock(self):
        estado = self.scope.activate('conta', 'maquina', 'projeto-a', 'doc-1')
        self.assertEqual(estado['state'], 'active')
        self.assertEqual(estado['project_id'], 'projeto-a')
        self.assertEqual(estado['started_at'], 1000.0)
        self.assertTrue(estado['session_id'])

    def test_opening_another_project_replaces_without_gap(self):
        a = self.scope.activate('conta', 'maquina', 'projeto-a', 'doc-1')
        self.clock.advance(60)
        b = self.scope.activate('conta', 'maquina', 'projeto-b', 'doc-2')
        self.assertNotEqual(a['session_id'], b['session_id'])
        self.assertEqual(b['project_id'], 'projeto-b')
        trechos = {s['session_id']: s for s in self.scope.segments('conta', 'maquina')}
        # A fecha exatamente quando B abre: sem lacuna e sem sobreposição.
        self.assertEqual(trechos[a['session_id']]['ended_at'], 1060.0)
        self.assertEqual(trechos[b['session_id']]['started_at'], 1060.0)
        self.assertEqual(trechos[a['session_id']]['end_reason'], 'replaced')

    def test_late_exit_from_old_tab_does_not_close_new_session(self):
        a = self.scope.activate('conta', 'maquina', 'projeto-a', 'doc-1')
        self.clock.advance(10)
        b = self.scope.activate('conta', 'maquina', 'projeto-b', 'doc-2')
        # A aba antiga só agora avisa que saiu.
        estado = self.scope.deactivate('conta', 'maquina', a['session_id'])
        self.assertEqual(estado['state'], 'active')
        self.assertEqual(estado['session_id'], b['session_id'])

    def test_reactivating_same_document_is_idempotent(self):
        a = self.scope.activate('conta', 'maquina', 'projeto-a', 'doc-1')
        self.clock.advance(5)
        b = self.scope.activate('conta', 'maquina', 'projeto-a', 'doc-1')
        self.assertEqual(a['session_id'], b['session_id'])
        self.assertEqual(b['started_at'], 1000.0)
        self.assertEqual(len(self.scope.segments('conta', 'maquina')), 1)

    def test_deactivate_closes_only_its_own_session(self):
        a = self.scope.activate('conta', 'maquina', 'projeto-a', 'doc-1')
        self.clock.advance(30)
        estado = self.scope.deactivate('conta', 'maquina', a['session_id'])
        self.assertEqual(estado['state'], 'inactive')
        trecho = self.scope.segments('conta', 'maquina')[0]
        self.assertEqual(trecho['ended_at'], 1030.0)
        self.assertEqual(trecho['end_reason'], 'left')

    def test_expires_at_last_confirmed_instant_not_at_discovery(self):
        a = self.scope.activate('conta', 'maquina', 'projeto-a', 'doc-1')
        self.clock.advance(30)
        self.scope.renew('conta', 'maquina', a['session_id'])
        visto = self.clock.now
        self.clock.advance(RENEWAL_TTL_SECONDS + 60)
        estado = self.scope.status('conta', 'maquina')
        self.assertEqual(estado['state'], 'inactive')
        trecho = self.scope.segments('conta', 'maquina')[0]
        # Não inventa o instante da queda: encerra no último sinal observado.
        self.assertEqual(trecho['ended_at'], visto)
        self.assertEqual(trecho['end_reason'], 'expired')

    def test_renewal_keeps_session_alive(self):
        a = self.scope.activate('conta', 'maquina', 'projeto-a', 'doc-1')
        for _ in range(10):
            self.clock.advance(30)
            self.scope.renew('conta', 'maquina', a['session_id'])
        self.assertEqual(self.scope.status('conta', 'maquina')['state'], 'active')

    def test_renewal_does_not_resurrect_closed_session(self):
        a = self.scope.activate('conta', 'maquina', 'projeto-a', 'doc-1')
        self.scope.deactivate('conta', 'maquina', a['session_id'])
        estado = self.scope.renew('conta', 'maquina', a['session_id'])
        self.assertEqual(estado['state'], 'inactive')

    def test_sessions_are_isolated_per_account_and_device(self):
        self.scope.activate('conta', 'maquina', 'projeto-a', 'doc-1')
        self.assertEqual(self.scope.status('outra', 'maquina')['state'], 'inactive')
        self.assertEqual(self.scope.status('conta', 'outra-maquina')['state'], 'inactive')

    def test_activation_requires_all_identifiers(self):
        with self.assertRaises(ValueError):
            self.scope.activate('conta', 'maquina', '', 'doc-1')

    def _trabalhar(self, session_id, segundos):
        """Simula o background renovando a cada 30 s, como em uso real."""
        decorrido = 0
        while decorrido < segundos:
            self.clock.advance(30)
            decorrido += 30
            self.scope.renew('conta', 'maquina', session_id)

    def test_history_preserves_past_sessions_for_sync(self):
        a = self.scope.activate('conta', 'maquina', 'projeto-a', 'doc-1')
        self._trabalhar(a['session_id'], 600)
        b = self.scope.activate('conta', 'maquina', 'projeto-b', 'doc-2')
        self._trabalhar(b['session_id'], 600)
        self.scope.deactivate('conta', 'maquina', b['session_id'])
        trechos = self.scope.segments('conta', 'maquina')
        self.assertEqual([t['project_id'] for t in trechos], ['projeto-a', 'projeto-b'])
        self.assertEqual(trechos[0]['ended_at'], trechos[1]['started_at'])
        self.assertEqual(a['session_id'], trechos[0]['session_id'])

    def test_switching_client_within_same_project_replaces_without_gap(self):
        a = self.scope.activate('conta', 'maquina', 'projeto-a', 'doc-1', 'cliente-x')
        self.clock.advance(60)
        b = self.scope.activate('conta', 'maquina', 'projeto-a', 'doc-1', 'cliente-y')
        self.assertNotEqual(a['session_id'], b['session_id'])
        self.assertEqual(b['client_id'], 'cliente-y')
        trechos = {s['session_id']: s for s in self.scope.segments('conta', 'maquina')}
        self.assertEqual(trechos[a['session_id']]['ended_at'], 1060.0)
        self.assertEqual(trechos[b['session_id']]['started_at'], 1060.0)

    def test_reactivating_same_project_and_client_is_idempotent(self):
        a = self.scope.activate('conta', 'maquina', 'projeto-a', 'doc-1', 'cliente-x')
        self.clock.advance(5)
        b = self.scope.activate('conta', 'maquina', 'projeto-a', 'doc-1', 'cliente-x')
        self.assertEqual(a['session_id'], b['session_id'])
        self.assertEqual(len(self.scope.segments('conta', 'maquina')), 1)

    def test_leaving_client_but_staying_in_project_replaces_session(self):
        a = self.scope.activate('conta', 'maquina', 'projeto-a', 'doc-1', 'cliente-x')
        self.clock.advance(20)
        b = self.scope.activate('conta', 'maquina', 'projeto-a', 'doc-1')
        self.assertNotEqual(a['session_id'], b['session_id'])
        self.assertIsNone(b['client_id'])

    def test_activation_without_client_defaults_to_none(self):
        a = self.scope.activate('conta', 'maquina', 'projeto-a', 'doc-1')
        self.assertIsNone(a['client_id'])

    def test_client_session_expires_like_a_plain_project_session(self):
        # Mesma regra de TTL que já existe para projeto (test_expires_at_last_
        # confirmed_instant_not_at_discovery): esquecer a pasta do cliente
        # aberta não pode deixar a sessão "presa" ativa para sempre.
        a = self.scope.activate('conta', 'maquina', 'projeto-a', 'doc-1', 'cliente-x')
        self.clock.advance(RENEWAL_TTL_SECONDS + 60)
        estado = self.scope.status('conta', 'maquina')
        self.assertEqual(estado['state'], 'inactive')
        trecho = self.scope.segments('conta', 'maquina')[0]
        self.assertEqual(trecho['client_id'], 'cliente-x')
        self.assertEqual(trecho['end_reason'], 'expired')

    def test_migrates_a_database_created_before_client_id_existed(self):
        """Instalações antigas já têm project_scope_sessions sem client_id.

        `create table if not exists` não adiciona coluna a uma tabela que já
        existe, então sem a migração guardada este cenário quebra com
        IndexError/OperationalError assim que o agente novo tenta ler ou
        gravar client_id."""
        old_schema = """
        create table if not exists project_scope_sessions (
         id text primary key,
         account text not null,
         device text not null,
         project_id text not null,
         document_id text not null,
         started_at real not null,
         last_seen real not null,
         ended_at real,
         end_reason text
        );
        create index if not exists idx_scope_open on project_scope_sessions(account, device, ended_at);
        """
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'offline-queue.sqlite3'
            db = sqlite3.connect(path)
            db.executescript(old_schema)
            db.commit()
            db.close()

            clock = FakeClock()
            scope = ProjectScope(path=str(path), clock=clock)
            try:
                colunas = {linha[1] for linha in scope._db.execute(
                    'pragma table_info(project_scope_sessions)').fetchall()}
                self.assertIn('client_id', colunas)

                self.assertEqual(scope.status('conta', 'maquina')['state'], 'inactive')

                a = scope.activate('conta', 'maquina', 'projeto-a', 'doc-1')
                self.assertEqual(a['state'], 'active')
                self.assertIsNone(a['client_id'])

                # Reativar o mesmo projeto/documento é idempotente mesmo vindo
                # de um banco migrado.
                clock.advance(5)
                a2 = scope.activate('conta', 'maquina', 'projeto-a', 'doc-1')
                self.assertEqual(a['session_id'], a2['session_id'])

                clock.advance(10)
                b = scope.activate('conta', 'maquina', 'projeto-b', 'doc-2', 'cliente-x')
                self.assertEqual(b['state'], 'active')
                self.assertEqual(b['client_id'], 'cliente-x')

                trechos = scope.segments('conta', 'maquina')
                self.assertEqual([t['project_id'] for t in trechos], ['projeto-a', 'projeto-b'])
                self.assertEqual(trechos[1]['client_id'], 'cliente-x')
            finally:
                scope.close()

if __name__ == '__main__':
    unittest.main()
