"""Transforma a evidência crua do native_official em episódios.

Um episódio é uma corrida ininterrupta do mesmo context_key: trechos só se
fundem quando o seguinte começa exatamente onde o anterior terminou. Uma
lacuna, ainda que de um segundo, inicia um episódio novo — os intervalos
ativos são evidência observada, não uma continuidade que o agente possa
presumir.
"""

import collections
import datetime as dt
import sqlite3
import uuid as _uuid

import native_official


class Episode:
    """Fim e intervalos precisam ser mutáveis durante a fusão, por isso não é
    um NamedTuple. Depois de construído, os chamadores apenas leem."""

    __slots__ = ('start', 'end', 'context_key', 'context_label', 'active_intervals', 'source_url')

    def __init__(self, start, end, context_key, context_label, active_intervals, source_url=''):
        self.start = start
        self.end = end
        self.context_key = context_key
        self.context_label = context_label
        self.active_intervals = active_intervals
        self.source_url = source_url

    def __eq__(self, other):
        return (isinstance(other, Episode) and self.start == other.start
                and self.end == other.end and self.context_key == other.context_key
                and self.context_label == other.context_label
                and self.source_url == other.source_url
                and self.active_intervals == other.active_intervals)

    def __repr__(self):
        return (f'Episode({self.start!r},{self.end!r},{self.context_key!r},'
                f'{self.context_label!r},{self.active_intervals!r},{self.source_url!r})')


def _piece_active_interval(start, end, active_seconds):
    """Ancora os segundos ativos observados no fim do trecho.

    O trecho só informa um total, não onde dentro dele a atividade ocorreu.
    Ancorar no fim, em vez de espalhar uniformemente, segue a convenção que o
    collection_coverage.py já usa para evidência amostrada do mesmo tipo e
    nunca antecipa o instante em que o trabalho começou.
    """
    span = (end - start).total_seconds()
    active_seconds = max(0.0, min(active_seconds, span))
    if active_seconds <= 0:
        return []
    if active_seconds >= span:
        return [(start, end)]
    return [(end - dt.timedelta(seconds=active_seconds), end)]


def _append_interval(intervals, novo):
    """Junta intervalos que se encostam, preservando as lacunas ociosas.

    Dois trechos cheios e adjacentes descrevem atividade contínua e viram um
    intervalo só. Já uma lacuna entre eles é tempo ocioso observado: fundir
    por cima dela inflaria o tempo ativo.
    """
    for inicio, fim in novo:
        if intervals and intervals[-1][1] == inicio:
            intervals[-1] = (intervals[-1][0], fim)
        else:
            intervals.append((inicio, fim))


def build_episodes(pieces):
    episodes = []
    current = None
    for piece in sorted(pieces):
        start, end, active_seconds, context_key, context_label, _hint, _app = piece[:7]
        source_url = piece[7] if len(piece) > 7 else ''
        interval = _piece_active_interval(start, end, active_seconds)
        if (current is not None and current.context_key == context_key
                and current.end == start and current.source_url == source_url):
            current.end = end
            if context_label.startswith(('Reunião · ', 'Vídeo · ')):
                current.context_label = context_label
            _append_interval(current.active_intervals, interval)
            continue
        if current is not None:
            episodes.append(current)
        intervals = []
        _append_interval(intervals, interval)
        current = Episode(start, end, context_key, context_label, intervals, source_url)
    if current is not None:
        episodes.append(current)
    return episodes


class Piece(collections.namedtuple(
        'Piece', 'start end context_key context_label active_intervals project_id scope_session_id source_url client_id')):
    __slots__ = ()

Piece.__new__.__defaults__ = ('', None)


def _session_bounds(session, now):
    """A sessão ainda aberta vale até agora — nunca até o fim do dia."""
    started = dt.datetime.fromtimestamp(session['started_at'], dt.timezone.utc)
    ended = (dt.datetime.fromtimestamp(session['ended_at'], dt.timezone.utc)
             if session['ended_at'] is not None else now)
    return started, ended


def _clip_intervals(intervals, start, end):
    clipped = []
    for a, b in intervals:
        left, right = max(a, start), min(b, end)
        if right > left:
            clipped.append((left, right))
    return clipped


def split_by_scope(episodes, scope_segments, now):
    """Corta cada episódio onde o histórico de sessões muda.

    As fronteiras são o início e o fim do episódio mais todo início ou fim de
    sessão que caia dentro dele. A semântica é [início, fim), que é o que
    permite trocar de projeto (ou de cliente dentro do mesmo projeto) no
    mesmo instante sem perder nem dobrar segundo.
    """
    sessions = [(*_session_bounds(s, now), s['project_id'], s.get('client_id'), s['session_id'])
                for s in scope_segments]
    pieces = []
    for episode in episodes:
        boundaries = {episode.start, episode.end}
        overlapping = []
        for started, ended, project_id, client_id, session_id in sessions:
            if ended > episode.start and started < episode.end:
                boundaries.add(max(episode.start, started))
                boundaries.add(min(episode.end, ended))
                overlapping.append((started, ended, project_id, client_id, session_id))
        points = sorted(boundaries)
        for left, right in zip(points, points[1:]):
            if right <= left:
                continue
            project_id, client_id, session_id = next(
                ((p, c, s) for a, b, p, c, s in overlapping if a <= left and b >= right),
                (None, None, None))
            pieces.append(Piece(
                left, right, episode.context_key, episode.context_label,
                _clip_intervals(episode.active_intervals, left, right),
                project_id, session_id, episode.source_url, client_id))
    return pieces


class SegmentIdentityStore:
    """Associa a identidade de um segmento a um UUID, gravado uma vez e reusado.

    O servidor exige isso: um segment_id só pode ser reenviado se a identidade
    (dispositivo, dia, contexto, projeto, sessão de escopo, início) não mudou.
    Gerar um UUID novo a cada sincronização faria todo lote parecer evidência
    inédita e anularia o caminho de correção do próprio servidor.

    Nulo é gravado como string vazia porque o SQLite proíbe expressões em
    PRIMARY KEY — normalizar na escrita evita precisar de coalesce na chave.
    """

    def __init__(self, path):
        self.db = sqlite3.connect(path, timeout=15)
        self.db.execute("""create table if not exists activity_segment_identities (
            device_id text not null, day text not null, context_key text not null,
            project_id text not null, scope_session_id text not null,
            start_epoch real not null, segment_id text not null,
            primary key(device_id,day,context_key,project_id,scope_session_id,start_epoch)
        )""")
        self.db.commit()

    def close(self):
        self.db.close()

    def id_for(self, device_id, day, piece):
        chave = (device_id, day, piece.context_key, piece.project_id or '',
                 piece.scope_session_id or '', piece.start.timestamp())
        row = self.db.execute(
            """select segment_id from activity_segment_identities
               where device_id=? and day=? and context_key=? and project_id=?
                 and scope_session_id=? and start_epoch=?""", chave).fetchone()
        if row:
            return row[0]
        segment_id = str(_uuid.uuid4())
        self.db.execute(
            """insert into activity_segment_identities(
                   device_id,day,context_key,project_id,scope_session_id,
                   start_epoch,segment_id)
               values(?,?,?,?,?,?,?)""", chave + (segment_id,))
        self.db.commit()
        return segment_id


def _iso(value):
    return value.astimezone(dt.timezone.utc).isoformat()


def build_day_payload(path, day, unprotect, core, scope_segments,
                      identity_store, device_id, captured=None):
    """Monta os segmentos do dia no formato que o ingest_activity_segments_v2 espera.

    `active_intervals` só vai quando a atividade é parcial: o servidor trata
    cheio e vazio como casos especiais, e mandar a lista nesses casos só
    aumentaria o lote e o risco de divergência de arredondamento.
    """
    pieces, captured, _coverage = native_official.iter_pieces(path, day, unprotect, core, captured)
    episodes = build_episodes(pieces)
    now = dt.datetime.now(dt.timezone.utc)
    cut_pieces = split_by_scope(episodes, scope_segments, now)
    day_text = day.isoformat() if hasattr(day, 'isoformat') else str(day)
    segments = []
    for piece in cut_pieces:
        duration = (piece.end - piece.start).total_seconds()
        active_seconds = round(sum(
            (b - a).total_seconds() for a, b in piece.active_intervals), 6)
        if active_seconds <= 0:
            continue
        segment = {
            'segment_id': identity_store.id_for(device_id, day_text, piece),
            'start_at': _iso(piece.start),
            'end_at': _iso(piece.end),
            'active_seconds': active_seconds,
            'context_key': piece.context_key,
            'context_label': piece.context_label,
            **({'source_url': piece.source_url} if piece.source_url else {}),
        }
        # project_id e scope_session_id andam juntos; nunca um sem o outro.
        # client_id só existe quando os dois existem (regra da própria sessão local).
        if piece.project_id is not None and piece.scope_session_id is not None:
            segment['project_id'] = piece.project_id
            segment['scope_session_id'] = piece.scope_session_id
            if piece.client_id is not None:
                segment['client_id'] = piece.client_id
        if active_seconds < duration:
            segment['active_intervals'] = [
                {'start_at': _iso(a), 'end_at': _iso(b)} for a, b in piece.active_intervals]
        segments.append(segment)
    return segments, captured
