"""Local evidence of observed collection intervals; never infer work from gaps."""
import datetime as dt
import hashlib
from pathlib import Path
import sqlite3

GAP_SECONDS = 300


def _merge(intervals):
    merged = []
    for start, end in sorted(intervals):
        if merged and start <= merged[-1][1]:
            merged[-1] = (merged[-1][0], max(merged[-1][1], end))
        else:
            merged.append((start, end))
    return merged


def _seconds(intervals):
    return sum((end - start).total_seconds() for start, end in _merge(intervals))


def summarize_day(path: Path, day: dt.date, now: dt.datetime | None = None,
                  device_id: str = '') -> dict:
    now = now or dt.datetime.now().astimezone()
    zone = now.tzinfo
    start_day = dt.datetime.combine(day, dt.time.min, zone)
    end_day = start_day + dt.timedelta(days=1)
    if not Path(path).exists():
        return {'observed_seconds': 0.0, 'active_seconds': 0.0,
                'gaps': [], 'collection_state': 'unavailable'}
    db = sqlite3.connect(path, timeout=15)
    try:
        rows = db.execute('''
            select started_at,ended_at,state,active_seconds,observed_seconds
            from native_events where day=? order by started_at,id
        ''', (day.isoformat(),)).fetchall()
    finally:
        db.close()
    observed = []
    active = []
    anchors = []
    for raw_start, raw_end, state, raw_active, raw_observed in rows:
        try:
            start = dt.datetime.fromisoformat(raw_start)
            end = dt.datetime.fromisoformat(raw_end)
            if start.tzinfo is None or end.tzinfo is None:
                continue
            start = max(start.astimezone(zone), start_day)
            end = min(end.astimezone(zone), end_day, now)
            if end < start:
                continue
            span = (end - start).total_seconds()
            seen = min(span, max(0.0, float(raw_observed or 0)))
            anchors.append(start)
            if seen:
                # A legacy row may span a pause but contain only a few sampled
                # seconds. Place those seconds at the end, leaving the pause open.
                seen_start = end - dt.timedelta(seconds=seen)
                observed.append((seen_start, end))
                if state in ('active', 'passive'):
                    worked = min(seen, max(0.0, float(raw_active or 0)))
                    if worked:
                        active.append((end - dt.timedelta(seconds=worked), end))
        except (TypeError, ValueError, OverflowError):
            continue
    if not anchors:
        return {'observed_seconds': 0.0, 'active_seconds': 0.0,
                'gaps': [], 'collection_state': 'unavailable'}
    points = _merge(observed)
    # Zero-length initial samples are anchors for a later observed interval.
    cursor = min(anchors)
    gaps = []
    for left, right in points:
        if (left - cursor).total_seconds() > GAP_SECONDS:
            gaps.append((cursor, left))
        cursor = max(cursor, right)
    if day == now.date() and (now - cursor).total_seconds() > GAP_SECONDS:
        gaps.append((cursor, now))
    result_gaps = []
    for left, right in gaps:
        identifier = hashlib.sha256(
            f'{device_id}|{left.astimezone(dt.timezone.utc).isoformat()}'.encode('utf-8')
        ).hexdigest()
        result_gaps.append({
            'id': identifier, 'started_at': left.isoformat(),
            'ended_at': right.isoformat(),
            'seconds': (right - left).total_seconds(), 'state': 'unobserved',
        })
    last_observed_at = points[-1][1] if points else max(anchors)
    trailing_unverified = (day < now.date() and
                           (end_day - last_observed_at).total_seconds() > GAP_SECONDS)
    return {
        'observed_seconds': _seconds(observed),
        'active_seconds': _seconds(active),
        'gaps': result_gaps,
        'last_observed_at': last_observed_at.isoformat(),
        'collection_state': 'incomplete' if gaps or trailing_unverified else 'collecting',
    }

