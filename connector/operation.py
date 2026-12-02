"""Operando ou visualizando: há quanto tempo houve uso do mouse ou teclado.

Guarda só intervalos por faixa de ociosidade, numa tabela à parte: o cálculo
das horas não passa por aqui. Não sabe quais teclas ou cliques foram usados.
"""
import bisect
import collections
import datetime as dt
from pathlib import Path
import sqlite3
import time

# Limite superior de cada faixa, em segundos; a última vai até a inatividade.
BANDS = (15, 30, 60)
OPERATING_SECONDS = 30
MAX_GAP_SECONDS = 5.0
RETENTION_DAYS = 30
MAX_ROWS = 500


def band_of(observation):
    """Faixa da amostra, ou None quando ela não conta como tempo ativo."""
    if observation.state == 'passive':
        return len(BANDS)
    if observation.state not in ('active', 'overlap'):
        return None
    return bisect.bisect_right(BANDS, max(0.0, float(observation.idle_seconds or 0)))


class OperationStore:
    def __init__(self, path):
        self.db = sqlite3.connect(Path(path), timeout=15)
        self.db.execute('pragma journal_mode=wal')
        self.db.execute('pragma synchronous=normal')
        self.db.execute("""create table if not exists native_operation(
            id integer primary key autoincrement, day text not null,
            started_at text not null, ended_at text not null, band integer not null)""")
        self.db.execute('create index if not exists native_operation_day_idx on native_operation(day)')
        cutoff = (dt.date.today() - dt.timedelta(days=RETENTION_DAYS)).isoformat()
        self.db.execute('delete from native_operation where day<?', (cutoff,))
        self.db.commit()
        self.last = None  # (id, faixa, fim, monotonic)

    def close(self):
        self.db.close()

    def record(self, observation, now=None, monotonic=None):
        now = now or dt.datetime.now().astimezone()
        monotonic = time.monotonic() if monotonic is None else monotonic
        band = band_of(observation)
        previous, self.last = self.last, None
        if band is None:
            return
        row_id = None
        if previous:
            prev_id, prev_band, prev_now, prev_monotonic = previous
            delta = monotonic - prev_monotonic
            wall = (now - prev_now).total_seconds()
            # Suspensão, amostra perdida ou relógio ajustado: não inventa intervalo.
            contiguous = 0 < delta <= MAX_GAP_SECONDS and abs(wall - delta) <= MAX_GAP_SECONDS and wall > 0
            if contiguous:
                start, day = prev_now, now.date().isoformat()
                if start.date() != now.date():
                    start = now.replace(hour=0, minute=0, second=0, microsecond=0)
                elif prev_band == band and prev_id is not None:
                    self.db.execute('update native_operation set ended_at=? where id=?', (now.isoformat(), prev_id))
                    row_id = prev_id
                if row_id is None and now > start:
                    row_id = self.db.execute(
                        'insert into native_operation(day,started_at,ended_at,band) values(?,?,?,?)',
                        (day, start.isoformat(), now.isoformat(), band)).lastrowid
                self.db.commit()
        self.last = (row_id, band, now, monotonic)


def intervals(path, day):
    db = sqlite3.connect(path, timeout=15)
    try:
        if not db.execute("select 1 from sqlite_master where type='table' and name='native_operation'").fetchone():
            return []
        rows = db.execute('select started_at,ended_at,band from native_operation where day=? order by started_at,id',
                          (day.isoformat(),)).fetchall()
    finally:
        db.close()
    result, cursor = [], float('-inf')
    for started, ended, band in rows:
        try:
            start = max(cursor, dt.datetime.fromisoformat(started).timestamp())
            end = dt.datetime.fromisoformat(ended).timestamp()
        except (TypeError, ValueError):
            continue
        if end > start:  # cada instante conta uma vez
            result.append((start, end, band))
            cursor = end
    return result


def _covered(bands, starts, start, end):
    seconds = collections.Counter()
    for position in range(max(0, bisect.bisect_right(starts, start) - 1), len(bands)):
        left, right, band = bands[position]
        if left >= end:
            break
        overlap = min(end, right) - max(start, left)
        if overlap > 0:
            seconds[band] += overlap
    return seconds


def summarize(pieces, bands, cutoff=OPERATING_SECONDS):
    """Linhas por contexto e endereço: tempo ativo medido e quanto dele foi operado."""
    starts = [item[0] for item in bands]
    totals = {}
    for start, end, seconds, key, label, _project, _app, source_url in pieces:
        left, right = start.timestamp(), end.timestamp()
        if right <= left:
            continue
        factor = min(1.0, max(0.0, seconds / (right - left)))
        covered = _covered(bands, starts, left, right)
        measured = sum(covered.values()) * factor
        if measured <= 0:
            continue
        operated = sum(v for band, v in covered.items() if band < len(BANDS) and BANDS[band] <= cutoff) * factor
        entry = totals.setdefault((key, source_url or ''), [label, 0.0, 0.0])
        entry[1] += measured
        entry[2] += min(operated, measured)
    rows = [{'context_key': key, 'context_label': label, 'source_url': url,
             'measured_seconds': round(measured, 3), 'operated_seconds': min(round(operated, 3), round(measured, 3))}
            for (key, url), (label, measured, operated) in totals.items() if measured >= 1]
    rows.sort(key=lambda row: (-row['measured_seconds'], row['context_key'], row['source_url']))
    return rows[:MAX_ROWS]
