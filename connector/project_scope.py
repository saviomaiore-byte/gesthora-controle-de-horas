"""Histórico local das sessões de foco por projeto.

O agente é a fonte da verdade: ele define o instante efetivo de início e fim.
A página informa intenção; quem decide o recorte é este módulo, porque é ele
que sobrevive a recarga de aba, suspensão do service worker e queda de rede.

Regra central: uma única sessão automática por conta/dispositivo. Abrir outro
projeto fecha a anterior no mesmo instante, sem lacuna e sem sobreposição.
"""

import sqlite3
import threading
import time
import uuid

PROTOCOL_VERSION = 1
# Renovação esperada a cada 30 s; three strikes antes de considerar morta.
RENEWAL_TTL_SECONDS = 90.0

STATE_INACTIVE = 'inactive'
STATE_ACTIVE = 'active'

SCHEMA = """
create table if not exists project_scope_sessions (
 id text primary key,
 account text not null,
 device text not null,
 project_id text not null,
 client_id text,
 document_id text not null,
 started_at real not null,
 last_seen real not null,
 ended_at real,
 end_reason text
);
create index if not exists idx_scope_open on project_scope_sessions(account, device, ended_at);
"""


def _synchronized(fn):
    """Serializa as transições: o servidor do agente atende em várias threads
    e a regra de sessão única depende de não haver duas transições em paralelo."""
    def wrapper(self, *args, **kwargs):
        with self._lock:
            return fn(self, *args, **kwargs)
    wrapper.__name__ = fn.__name__
    wrapper.__doc__ = fn.__doc__
    return wrapper


class ProjectScope:
    def __init__(self, path=':memory:', clock=time.time):
        self._clock = clock
        # O servidor HTTP do agente é multi-thread: sem isto, a conexão criada
        # na thread principal falharia ao ser usada no handler. O lock mantém
        # as transições serializadas, que é o que a regra de sessão única exige.
        self._lock = threading.RLock()
        self._db = sqlite3.connect(path, check_same_thread=False)
        self._db.row_factory = sqlite3.Row
        self._db.executescript(SCHEMA)
        self._migrate_client_id_column()
        self._db.commit()

    def close(self):
        self._db.close()

    # ---- consulta -------------------------------------------------------
    @_synchronized
    def status(self, account, device):
        self._expire(account, device)
        return self._state(self._open_session(account, device))

    # ---- transições -----------------------------------------------------
    @_synchronized
    def activate(self, account, device, project_id, document_id, client_id=None):
        """Fecha a sessão anterior e abre uma nova no mesmo instante.

        Persistimos antes de devolver sucesso: se o processo cair logo depois,
        o intervalo já está gravado e não vira tempo perdido.
        """
        if not (account and device and project_id and document_id):
            raise ValueError('conta, dispositivo, projeto e documento são obrigatórios')
        now = self._clock()
        self._expire(account, device, now)
        atual = self._open_session(account, device)
        if atual is not None:
            # Reativar o mesmo projeto no mesmo documento é idempotente: StrictMode
            # e BFCache remontam a página e não podem picotar a sessão.
            if (atual['project_id'] == project_id
                    and atual['document_id'] == document_id
                    and atual['client_id'] == client_id):
                self._touch(atual['id'], now)
                return self._state(self._open_session(account, device))
            self._close(atual['id'], now, 'replaced')
        session_id = str(uuid.uuid4())
        self._db.execute(
            'insert into project_scope_sessions'
            ' (id, account, device, project_id, client_id, document_id, started_at, last_seen)'
            ' values (?,?,?,?,?,?,?,?)',
            (session_id, account, device, project_id, client_id, document_id, now, now))
        self._db.commit()
        return self._state(self._open_session(account, device))

    @_synchronized
    def deactivate(self, account, device, session_id, reason='left'):
        """Fecha somente a sessão indicada.

        Uma saída atrasada da aba A não pode encerrar a sessão que a aba B
        acabou de abrir — por isso o fechamento é por id, nunca "a atual".
        """
        now = self._clock()
        row = self._db.execute(
            'select * from project_scope_sessions where id=? and account=? and device=?',
            (session_id, account, device)).fetchone()
        if row is not None and row['ended_at'] is None:
            self._close(session_id, now, reason)
        self._expire(account, device, now)
        return self._state(self._open_session(account, device))

    @_synchronized
    def renew(self, account, device, session_id):
        """Mantém a sessão viva. Sessão já encerrada não ressuscita."""
        now = self._clock()
        self._expire(account, device, now)
        row = self._db.execute(
            'select * from project_scope_sessions where id=? and account=? and device=?',
            (session_id, account, device)).fetchone()
        if row is not None and row['ended_at'] is None:
            self._touch(session_id, now)
        return self._state(self._open_session(account, device))

    # ---- leitura para a sincronização ----------------------------------
    @_synchronized
    def segments(self, account, device, since=None, until=None):
        """Sessões fechadas e abertas no intervalo, para recortar a captura.

        Devolve o histórico, não o projeto "ativo agora": atribuir o passado ao
        projeto atual é exatamente o erro que este módulo existe para evitar.
        """
        sql = ('select * from project_scope_sessions where account=? and device=?'
               ' and (ended_at is null or ended_at >= ?) and started_at <= ?'
               ' order by started_at')
        low = 0.0 if since is None else since
        high = self._clock() if until is None else until
        rows = self._db.execute(sql, (account, device, low, high)).fetchall()
        return [{'session_id': r['id'], 'project_id': r['project_id'],
                 'client_id': r['client_id'],
                 'started_at': r['started_at'], 'ended_at': r['ended_at'],
                 'end_reason': r['end_reason']} for r in rows]

    # ---- internos -------------------------------------------------------
    def _migrate_client_id_column(self):
        """Bancos de instalações anteriores a este recurso já têm a tabela
        sem client_id; `create table if not exists` não adiciona colunas a
        uma tabela que já existe, então o upgrade precisa de um ALTER
        explícito, guardado por uma checagem de esquema."""
        colunas = {linha[1] for linha in self._db.execute(
            'pragma table_info(project_scope_sessions)').fetchall()}
        if 'client_id' not in colunas:
            self._db.execute(
                'alter table project_scope_sessions add column client_id text')

    def _open_session(self, account, device):
        return self._db.execute(
            'select * from project_scope_sessions'
            ' where account=? and device=? and ended_at is null'
            ' order by started_at desc limit 1', (account, device)).fetchone()

    def _touch(self, session_id, now):
        self._db.execute('update project_scope_sessions set last_seen=? where id=?',
                         (now, session_id))
        self._db.commit()

    def _close(self, session_id, now, reason):
        self._db.execute(
            'update project_scope_sessions set ended_at=?, end_reason=? where id=? and ended_at is null',
            (now, reason, session_id))
        self._db.commit()

    def _expire(self, account, device, now=None):
        """Sem renovação, encerra no último instante verificado.

        Não inventamos o momento da queda: usamos last_seen, assumindo apenas o
        que foi efetivamente observado.
        """
        agora = self._clock() if now is None else now
        limite = agora - RENEWAL_TTL_SECONDS
        self._db.execute(
            'update project_scope_sessions set ended_at=last_seen, end_reason=?'
            ' where account=? and device=? and ended_at is null and last_seen < ?',
            ('expired', account, device, limite))
        self._db.commit()

    def _state(self, row):
        if row is None:
            return {'state': STATE_INACTIVE, 'protocol_version': PROTOCOL_VERSION,
                    'project_id': None, 'client_id': None, 'session_id': None,
                    'device': None, 'started_at': None}
        return {'state': STATE_ACTIVE, 'protocol_version': PROTOCOL_VERSION,
                'project_id': row['project_id'], 'client_id': row['client_id'],
                'session_id': row['id'], 'device': row['device'],
                'started_at': row['started_at']}


class BoundScope:
    """Amarra conta e dispositivo, para o servidor HTTP não precisar conhecê-los.

    Quem sabe qual conta está pareada é o agente; o coletor só roteia. Assim o
    identificador de conta nunca vem do corpo da requisição, que é controlado
    pelo navegador.
    """

    def __init__(self, scope, account, device):
        self._scope = scope
        self._account = account
        self._device = device

    def activate(self, project_id, document_id, client_id=None):
        return self._scope.activate(
            self._account, self._device, project_id, document_id, client_id)

    def deactivate(self, session_id, reason='left'):
        return self._scope.deactivate(self._account, self._device, session_id, reason)

    def renew(self, session_id):
        return self._scope.renew(self._account, self._device, session_id)

    def status(self):
        return self._scope.status(self._account, self._device)

    def segments(self, since=None, until=None):
        return self._scope.segments(self._account, self._device, since, until)
