"""Native Windows foreground collector used only for local comparison.

It records application/window intervals in the encrypted local SQLite store.
No native event is uploaded while the collector is in comparison mode.
"""
from dataclasses import dataclass
import ctypes
from ctypes import wintypes
import datetime as dt
import json
import os
from pathlib import Path
import sqlite3
import time


POLL_SECONDS = 2
IDLE_SECONDS = 180
MAX_SAMPLE_SECONDS = POLL_SECONDS * 2.5
PRIVATE_MARKERS = ('inprivate', 'incognito', 'janela privada', 'navegação privada')


def canonical_site(name):
    value = str(name or '').strip().casefold().rstrip('.')
    if value.startswith('www.'):
        value = value[4:]
    if value in ('127.0.0.1', '::1'):
        value = 'localhost'
    return value


def canonical_app(name):
    value = str(name or 'unknown').strip().casefold()
    if value.endswith('.exe'):
        value = value[:-4]
    aliases = {
        'msedge': 'edge',
        'google-chrome': 'chrome',
    }
    return aliases.get(value, value or 'unknown')


@dataclass(frozen=True)
class Observation:
    app: str
    title: str
    state: str
    idle_seconds: float = 0.0


class LASTINPUTINFO(ctypes.Structure):
    _fields_ = [('cbSize', wintypes.UINT), ('dwTime', wintypes.DWORD)]


def _configure_windows_api():
    if os.name != 'nt':
        return None
    user32 = ctypes.WinDLL('user32', use_last_error=True)
    kernel32 = ctypes.WinDLL('kernel32', use_last_error=True)
    user32.GetForegroundWindow.restype = wintypes.HWND
    user32.GetWindowTextLengthW.argtypes = [wintypes.HWND]
    user32.GetWindowTextLengthW.restype = ctypes.c_int
    user32.GetWindowTextW.argtypes = [wintypes.HWND, wintypes.LPWSTR, ctypes.c_int]
    user32.GetWindowTextW.restype = ctypes.c_int
    user32.GetWindowThreadProcessId.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.DWORD)]
    user32.GetWindowThreadProcessId.restype = wintypes.DWORD
    user32.GetLastInputInfo.argtypes = [ctypes.POINTER(LASTINPUTINFO)]
    user32.GetLastInputInfo.restype = wintypes.BOOL
    user32.OpenInputDesktop.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.DWORD]
    user32.OpenInputDesktop.restype = wintypes.HANDLE
    user32.CloseDesktop.argtypes = [wintypes.HANDLE]
    user32.CloseDesktop.restype = wintypes.BOOL
    kernel32.GetTickCount64.restype = ctypes.c_ulonglong
    kernel32.OpenProcess.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.DWORD]
    kernel32.OpenProcess.restype = wintypes.HANDLE
    kernel32.QueryFullProcessImageNameW.argtypes = [
        wintypes.HANDLE, wintypes.DWORD, wintypes.LPWSTR,
        ctypes.POINTER(wintypes.DWORD)]
    kernel32.QueryFullProcessImageNameW.restype = wintypes.BOOL
    kernel32.CloseHandle.argtypes = [wintypes.HANDLE]
    return user32, kernel32


_APIS = _configure_windows_api()


def _desktop_unlocked():
    user32, _ = _APIS
    desktop = user32.OpenInputDesktop(0, False, 0x0100)
    if not desktop:
        return False
    user32.CloseDesktop(desktop)
    return True


def _idle_seconds():
    user32, kernel32 = _APIS
    info = LASTINPUTINFO()
    info.cbSize = ctypes.sizeof(info)
    if not user32.GetLastInputInfo(ctypes.byref(info)):
        return IDLE_SECONDS
    elapsed_ms = (kernel32.GetTickCount64() - info.dwTime) & 0xffffffff
    return max(0.0, elapsed_ms / 1000.0)


def _process_name(hwnd):
    user32, kernel32 = _APIS
    pid = wintypes.DWORD()
    user32.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
    if not pid.value:
        return 'unknown.exe'
    handle = kernel32.OpenProcess(0x1000, False, pid.value)
    if not handle:
        return 'unknown.exe'
    try:
        size = wintypes.DWORD(1024)
        buffer = ctypes.create_unicode_buffer(size.value)
        if not kernel32.QueryFullProcessImageNameW(
                handle, 0, buffer, ctypes.byref(size)):
            return 'unknown.exe'
        return Path(buffer.value).name.lower() or 'unknown.exe'
    finally:
        kernel32.CloseHandle(handle)


def observe():
    if _APIS is None:
        return Observation('', '', 'unsupported')
    user32, _ = _APIS
    if not _desktop_unlocked():
        return Observation('', '', 'locked')
    hwnd = user32.GetForegroundWindow()
    if not hwnd:
        return Observation('', '', 'no_window')
    app = _process_name(hwnd)
    # The lock screen can still expose an accessible input desktop.
    if canonical_app(app) == 'lockapp':
        return Observation('', '', 'locked')
    idle_seconds = _idle_seconds()
    if idle_seconds >= IDLE_SECONDS:
        return Observation('', '', 'idle', idle_seconds)
    length = min(max(user32.GetWindowTextLengthW(hwnd), 0), 512)
    buffer = ctypes.create_unicode_buffer(length + 1)
    user32.GetWindowTextW(hwnd, buffer, length + 1)
    title = ' '.join(buffer.value.split())[:300]
    lowered = title.casefold()
    if any(marker in lowered for marker in PRIVATE_MARKERS):
        return Observation(app, '', 'private')
    return Observation(app, title, 'active')


class NativeStore:
    def __init__(self, path, protect, unprotect):
        self.path = Path(path)
        self.path.parent.mkdir(parents=True, exist_ok=True)
        self.protect = protect
        self.unprotect = unprotect
        self.db = sqlite3.connect(self.path, timeout=15)
        self.db.execute('pragma journal_mode=wal')
        self.db.execute('pragma synchronous=full')
        self.db.execute("""
            create table if not exists native_events (
                id integer primary key autoincrement,
                day text not null,
                started_at text not null,
                ended_at text not null,
                app text not null,
                title blob not null,
                state text not null,
                active_seconds real not null default 0
            )
        """)
        columns = {
            row[1] for row in self.db.execute(
                'pragma table_info(native_events)').fetchall()
        }
        if 'observed_seconds' not in columns:
            self.db.execute(
                'alter table native_events add column observed_seconds real not null default 0')
        self.db.execute("""
            update native_events set observed_seconds=active_seconds
            where state='active' and observed_seconds=0 and active_seconds>0
        """)
        self.db.execute("""
            update native_events
            set state='locked',active_seconds=0
            where lower(app) in ('lockapp','lockapp.exe')
              and state<>'locked'
        """)
        self.db.execute("""
            create index if not exists native_events_day_idx
            on native_events(day)
        """)
        self.db.execute("""
            create table if not exists collector_comparisons (
                day text primary key,
                activitywatch_seconds real not null,
                native_seconds real not null,
                difference_seconds real not null,
                equivalence_percent real not null,
                native_coverage_seconds real not null,
                details text not null,
                compared_at text not null
            )
        """)
        self.db.commit()
        self.last_id = None
        self.last_signature = None
        self.last_monotonic = None

    def close(self):
        self.db.close()

    def _rewind_idle_period(self, now, idle_seconds):
        cutoff = now - dt.timedelta(seconds=max(0.0, idle_seconds))
        removed = 0.0
        rows = self.db.execute("""
            select id,started_at,ended_at,active_seconds,observed_seconds
            from native_events
            where day=? and state='active' and ended_at>?
            order by started_at
        """, (now.date().isoformat(), cutoff.isoformat())).fetchall()
        for event_id, started_at, ended_at, active, observed in rows:
            started = dt.datetime.fromisoformat(started_at)
            ended = dt.datetime.fromisoformat(ended_at)
            duration = max(0.0, (ended - started).total_seconds())
            if duration <= 0:
                continue
            overlap = max(
                0.0, (ended - max(started, cutoff)).total_seconds())
            fraction = min(1.0, overlap / duration)
            removed_observed = float(observed or 0) * fraction
            removed += removed_observed
            new_end = min(ended, cutoff)
            if new_end < started:
                new_end = started
            self.db.execute("""
                update native_events
                set ended_at=?,active_seconds=?,observed_seconds=?
                where id=?
            """, (
                new_end.isoformat(),
                max(0.0, float(active or 0) * (1.0 - fraction)),
                max(0.0, float(observed or 0) - removed_observed),
                event_id,
            ))
        return cutoff, removed

    def record(self, observation, now=None, monotonic=None):
        now = now or dt.datetime.now().astimezone()
        monotonic = time.monotonic() if monotonic is None else monotonic
        signature = (observation.app, observation.title, observation.state,
                     now.date().isoformat())
        if (observation.state == 'idle' and observation.idle_seconds > 0
                and (self.last_signature is None
                     or self.last_signature[2] != 'idle')):
            cutoff, removed = self._rewind_idle_period(
                now, observation.idle_seconds)
            cursor = self.db.execute("""
                insert into native_events(
                    day,started_at,ended_at,app,title,state,active_seconds,
                    observed_seconds)
                values(?,?,?,?,?,?,?,?)
            """, (now.date().isoformat(), cutoff.isoformat(),
                  now.isoformat(), '', b'', 'idle', 0.0, removed))
            self.last_id = cursor.lastrowid
            self.last_signature = signature
            self.last_monotonic = monotonic
            self.db.commit()
            return
        delta = 0.0
        if self.last_monotonic is not None:
            delta = min(max(0.0, monotonic - self.last_monotonic),
                        MAX_SAMPLE_SECONDS)
        active_delta = delta if observation.state == 'active' else 0.0
        ended = now.isoformat()
        if self.last_id is not None and signature == self.last_signature:
            self.db.execute("""
                update native_events
                set ended_at=?,active_seconds=active_seconds+?,
                    observed_seconds=observed_seconds+?
                where id=?
            """, (ended, active_delta, delta, self.last_id))
        else:
            encrypted_title = self.protect(
                observation.title.encode('utf-8')) if observation.title else b''
            cursor = self.db.execute("""
                insert into native_events(
                    day,started_at,ended_at,app,title,state,active_seconds,
                    observed_seconds)
                values(?,?,?,?,?,?,?,?)
            """, (now.date().isoformat(), ended, ended, observation.app,
                  encrypted_title, observation.state, 0.0, 0.0))
            self.last_id = cursor.lastrowid
            self.last_signature = signature
        self.last_monotonic = monotonic
        self.db.commit()

    def native_summary(self, day):
        day_text = day.isoformat() if hasattr(day, 'isoformat') else str(day)
        rows = self.db.execute("""
            select app,sum(active_seconds)
            from native_events
            where day=? and state='active'
            group by app order by sum(active_seconds) desc
        """, (day_text,)).fetchall()
        coverage = self.db.execute("""
            select coalesce(
              (julianday(max(ended_at))-julianday(min(started_at)))*86400,0)
            from native_events where day=?
        """, (day_text,)).fetchone()[0]
        apps = {}
        for app, seconds in rows:
            key = canonical_app(app)
            apps[key] = apps.get(key, 0.0) + float(seconds or 0)
        return sum(apps.values()), apps, max(0.0, float(coverage or 0))

    def state_summary(self, day):
        day_text = day.isoformat() if hasattr(day, 'isoformat') else str(day)
        rows = self.db.execute("""
            select state,sum(observed_seconds)
            from native_events where day=? group by state
        """, (day_text,)).fetchall()
        return {state: float(seconds or 0) for state, seconds in rows}

    def compare(self, day, activitywatch_rows, browser_summary=None):
        day_text = day.isoformat() if hasattr(day, 'isoformat') else str(day)
        bounds = self.db.execute("""
            select min(started_at),max(ended_at)
            from native_events where day=?
        """, (day_text,)).fetchone()
        start = dt.datetime.fromisoformat(bounds[0]) if bounds and bounds[0] else None
        end = dt.datetime.fromisoformat(bounds[1]) if bounds and bounds[1] else None
        aw_apps = {}
        aw_sites = {}
        browser_start = browser_end = None
        if browser_summary:
            try:
                browser_start = dt.datetime.fromisoformat(
                    browser_summary.get('started_at'))
                browser_end = dt.datetime.fromisoformat(
                    browser_summary.get('ended_at'))
            except (TypeError, ValueError):
                browser_start = browser_end = None
        for row in activitywatch_rows:
            minute_start = None
            minute = row.get('minute_start')
            if minute and start and end:
                try:
                    minute_start = dt.datetime.fromisoformat(
                        str(minute).replace('Z', '+00:00'))
                    minute_end = minute_start + dt.timedelta(minutes=1)
                    if minute_end <= start or minute_start >= end:
                        continue
                except ValueError:
                    continue
            elif minute and not start:
                continue
            seconds = float(row.get('active_seconds') or 0)
            app = canonical_app(row.get('app'))
            aw_apps[app] = aw_apps.get(app, 0.0) + seconds
            context = str(row.get('context_key') or '').casefold()
            site = None
            if context.startswith('site:'):
                site = canonical_site(context[5:])
            elif context == 'project:pactum':
                site = 'lovable.dev'
            elif context == 'project:hour-counter':
                site = 'app.exemplo.com.br'
            elif context.startswith('app:chatgpt.exe:'):
                site = 'chatgpt.com'
            elif context.startswith('app:claude.exe:'):
                site = 'claude.ai'
            within_browser_window = (
                not browser_start or not browser_end or not minute_start
                or (minute_start + dt.timedelta(minutes=1) > browser_start
                    and minute_start < browser_end))
            if site and within_browser_window:
                site = canonical_site(site)
                aw_sites[site] = aw_sites.get(site, 0.0) + seconds
        aw_total = sum(aw_apps.values())
        native_total, native_apps, coverage = self.native_summary(day)
        native_states = self.state_summary(day)
        denominator = max(aw_total, native_total, 1.0)
        difference = native_total - aw_total
        equivalence = max(0.0, 100.0 * (1.0 - abs(difference) / denominator))
        details = {
            'activitywatch_apps': aw_apps,
            'native_apps': native_apps,
            'native_states': native_states,
        }
        if (browser_summary is not None
                and int(browser_summary.get('events') or 0) > 0):
            extension_sites = {}
            for site, seconds in (browser_summary.get('sites') or {}).items():
                key = canonical_site(site)
                extension_sites[key] = extension_sites.get(key, 0.0) + float(seconds or 0)
            extension_total = float(browser_summary.get('seconds') or 0)
            aw_browser_total = sum(aw_sites.values())
            browser_denominator = max(aw_browser_total, extension_total, 1.0)
            browser_equivalence = max(
                0.0, 100.0 * (
                    1.0 - abs(extension_total - aw_browser_total)
                    / browser_denominator))
            details['browser_comparison'] = {
                'activitywatch_sites': aw_sites,
                'extension_sites': extension_sites,
                'activitywatch_seconds': aw_browser_total,
                'extension_seconds': extension_total,
                'difference_seconds': extension_total - aw_browser_total,
                'equivalence_percent': browser_equivalence,
                'event_count': int(browser_summary.get('events') or 0),
            }
        compared = dt.datetime.now(dt.timezone.utc).isoformat()
        self.db.execute("""
            insert into collector_comparisons(
              day,activitywatch_seconds,native_seconds,difference_seconds,
              equivalence_percent,native_coverage_seconds,details,compared_at)
            values(?,?,?,?,?,?,?,?)
            on conflict(day) do update set
              activitywatch_seconds=excluded.activitywatch_seconds,
              native_seconds=excluded.native_seconds,
              difference_seconds=excluded.difference_seconds,
              equivalence_percent=excluded.equivalence_percent,
              native_coverage_seconds=excluded.native_coverage_seconds,
              details=excluded.details,
              compared_at=excluded.compared_at
        """, (day_text, aw_total, native_total, difference, equivalence,
              coverage, json.dumps(details, separators=(',', ':')), compared))
        self.db.commit()
        return {
            'day': day_text,
            'activitywatch_seconds': aw_total,
            'native_seconds': native_total,
            'difference_seconds': difference,
            'equivalence_percent': equivalence,
            'native_coverage_seconds': coverage,
            'details': details,
            'compared_at': compared,
        }

    def comparisons(self, limit=7):
        rows = self.db.execute("""
            select day,activitywatch_seconds,native_seconds,difference_seconds,
                   equivalence_percent,native_coverage_seconds,details,compared_at
            from collector_comparisons order by day desc limit ?
        """, (limit,)).fetchall()
        result = []
        for row in rows:
            result.append({
                'day': row[0],
                'activitywatch_seconds': row[1],
                'native_seconds': row[2],
                'difference_seconds': row[3],
                'equivalence_percent': row[4],
                'native_coverage_seconds': row[5],
                'details': json.loads(row[6]) if row[6] else {},
                'compared_at': row[7],
            })
        return result
