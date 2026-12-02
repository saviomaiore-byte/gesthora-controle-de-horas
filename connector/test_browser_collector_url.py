import sqlite3
import tempfile
import unittest
from pathlib import Path

from browser_collector import BrowserStore, normalize_page_url


class NormalizePageUrlTests(unittest.TestCase):
    def test_keeps_origin_and_path_but_discards_credentials_query_and_fragment(self):
        self.assertEqual(
            normalize_page_url('https://user:secret@example.com:8443/work/item?token=secret#section'),
            'https://example.com:8443/work/item',
        )

    def test_rejects_non_web_schemes_and_empty_values(self):
        self.assertEqual(normalize_page_url('chrome://settings'), '')
        self.assertEqual(normalize_page_url(''), '')

    def test_normalizes_root_path_and_trailing_slash(self):
        self.assertEqual(normalize_page_url('https://Example.com'), 'https://example.com/')
        self.assertEqual(normalize_page_url('https://example.com/a/'), 'https://example.com/a/')

    def test_store_migrates_and_encrypts_sanitized_page_url(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'events.sqlite3'
            protect = lambda value: b'enc:' + value
            store = BrowserStore(path, protect)
            store.record('edge', 'example.com', 'Work', source_url=
                         'https://user:secret@example.com/work?token=secret#section')
            db = sqlite3.connect(path)
            columns = {row[1] for row in db.execute('pragma table_info(browser_events)')}
            encrypted = db.execute('select source_url from browser_events').fetchone()[0]
            db.close()
            self.assertIn('source_url', columns)
            self.assertEqual(encrypted, b'enc:https://example.com/work')
            self.assertNotIn(b'secret', encrypted)


if __name__ == '__main__':
    unittest.main()
