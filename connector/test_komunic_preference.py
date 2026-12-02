import collections
import datetime as dt
from pathlib import Path
import sqlite3
import tempfile
import unittest

import hour_counter as core
import native_official

HOST = 'app.komunic.net'
BARE = 'https://app.komunic.net/newchat'
DAY = dt.date(2026, 9, 30)


def at(clock):
    return f'2026-09-30T06:{clock}-03:00'


class KomunicPreferenceTests(unittest.TestCase):
    def seconds(self, events, until='10:00', tab_column=True):
        """events: (mm:ss[.fff], evento, url, aba[, navegador])"""
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'queue.sqlite3'
            db = sqlite3.connect(path)
            db.execute("""create table native_events(
                id integer primary key,day text,started_at text,ended_at text,
                app text,title blob,state text,active_seconds real,observed_seconds real)""")
            db.execute("""create table browser_events(
                id integer primary key,captured_at text,day text,browser text,host text,title blob,
                event text,event_id text,conv_id text,source_url blob%s)""" % (',tab_id integer' if tab_column else ''))
            start, end = dt.datetime.fromisoformat(at('00:00')), dt.datetime.fromisoformat(at(until))
            total = (end - start).total_seconds()
            db.execute("insert into native_events values(1,'2026-09-30',?,?,'msedge.exe',?,'active',?,?)",
                       (at('00:00'), at(until), b'Komunic', total, total))
            for clock, event, url, tab, *browser in events:
                host = url.split('/')[2]
                values = [at(clock), '2026-09-30', (browser or ['edge'])[0], host, b'Komunic', event, url.encode()]
                if tab_column:
                    values.append(tab)
                db.execute('insert into browser_events(captured_at,day,browser,host,title,event,source_url%s) values(%s)' % (
                    ',tab_id' if tab_column else '', ','.join('?' * len(values))), values)
            db.commit(); db.close()
            pieces, _, _ = native_official.iter_pieces(path, DAY, lambda v: v, core)
        sums = collections.Counter()
        for piece in pieces:
            if piece[7]:
                sums[piece[7]] += round(piece[2], 3)
        return dict(sums)

    def test_two_extensions_on_the_same_tab_keep_the_chat_number(self):
        n = BARE + '/chat/517'
        result = self.seconds([
            ('00:00', 'updated', n, 1), ('00:00', 'updated', BARE, 1),
            ('00:18.8', 'heartbeat', BARE, 1), ('00:27.6', 'heartbeat', n, 1),
            ('00:48.8', 'heartbeat', BARE, 1), ('00:57.6', 'heartbeat', n, 1),
        ], until='01:10')
        self.assertEqual(result, {n: 70.0})

    def test_order_inside_the_pair_does_not_matter(self):
        a, b = BARE + '/chat/501', BARE + '/chat/517'
        result = self.seconds([
            ('00:00', 'updated', BARE, 1), ('00:00.001', 'updated', a, 1),
            ('00:20', 'heartbeat', BARE, 1),
            ('00:30', 'updated', b, 1), ('00:30.001', 'updated', BARE, 1),
            ('00:45', 'heartbeat', b, 1),
        ], until='01:00')
        self.assertEqual({k: round(v) for k, v in result.items()}, {a: 30, b: 30})

    def test_single_extension_closing_the_chat_stops_counting_it(self):
        n = BARE + '/chat/94'
        result = self.seconds([
            ('00:00', 'updated', n, 1), ('00:20', 'updated', BARE, 1), ('00:40', 'updated', n, 1),
        ], until='01:00')
        self.assertEqual(result, {n: 40.0, BARE: 20.0})

    def test_leaving_the_chat_with_two_extensions_counts_the_empty_screen(self):
        n = BARE + '/chat/94'
        result = self.seconds([
            ('00:00', 'updated', n, 1), ('00:00', 'updated', BARE, 1),
            ('00:20', 'updated', BARE, 1), ('00:20', 'updated', BARE, 1),
            ('00:40', 'heartbeat', BARE, 1),
        ], until='01:00')
        self.assertEqual(result, {n: 20.0, BARE: 40.0})

    def test_other_tab_or_browser_does_not_borrow_the_number(self):
        n = BARE + '/chat/94'
        result = self.seconds([
            ('00:00', 'updated', n, 1), ('00:00', 'updated', BARE, 1),
            ('00:20', 'active', BARE, 2), ('00:40', 'active', n, 1), ('00:40', 'active', BARE, 1),
        ], until='01:00')
        self.assertEqual(result, {n: 40.0, BARE: 20.0})

    def test_old_database_without_tab_column_still_collects(self):
        self.assertEqual(self.seconds([('00:00', 'updated', BARE, None)], until='00:30', tab_column=False), {BARE: 30.0})

    def test_other_sites_are_untouched(self):
        u, n = 'https://exemplo.com/newchat', 'https://exemplo.com/newchat/chat/9'
        result = self.seconds([('00:00', 'updated', n, 1), ('00:00', 'updated', u, 1)], until='00:30')
        self.assertEqual(result, {u: 30.0})


if __name__ == '__main__':
    unittest.main()
