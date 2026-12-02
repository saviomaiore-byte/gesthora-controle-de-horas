"""Optional ActivityWatch evidence for a user-reviewed native collection gap."""
import datetime as dt
import math

import hour_counter as core


def suggest_gap(day: dt.date, start: dt.datetime, end: dt.datetime,
                hostname: str, rows=None) -> dict | None:
    if rows is None:
        try:
            rows, _ = core.collect(day, hostname)
        except (core.SafeError, OSError, ValueError):
            return None
    seconds = 0.0
    contexts = []
    for row in rows:
        try:
            minute = dt.datetime.fromisoformat(row['minute_start'])
            stop = minute + dt.timedelta(minutes=1)
            overlap = max(0.0, (min(stop, end) - max(minute, start)).total_seconds())
            if overlap <= 0:
                continue
            seconds += min(float(row.get('active_seconds') or 0), overlap)
            label = str(row.get('context_label') or row.get('app') or '').strip()
            if label and label not in contexts:
                contexts.append(label[:160])
        except (KeyError, TypeError, ValueError):
            continue
    if seconds <= 0:
        return None
    return {'source': 'ActivityWatch',
            'minutes': min(math.ceil(seconds / 60), math.ceil((end - start).total_seconds() / 60)),
            'contexts': contexts[:5]}

