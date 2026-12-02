import json
import os
import re
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
NAMES = os.path.join(ROOT, '.gesthora-nomes.json')


class GestHoraNamesTests(unittest.TestCase):
    def load(self):
        with open(NAMES, encoding='utf-8') as handle:
            return json.load(handle)

    def test_is_a_non_empty_object(self):
        names = self.load()
        self.assertIsInstance(names, dict)
        self.assertGreater(len(names), 10)

    def test_every_key_exists_in_the_repository(self):
        for key in self.load():
            path = os.path.join(ROOT, *key.rstrip('/').split('/'))
            if key.endswith('/'):
                self.assertTrue(os.path.isdir(path), key)
            else:
                self.assertTrue(os.path.isfile(path), key)

    def test_values_are_readable(self):
        for key, value in self.load().items():
            self.assertTrue(value.strip(), key)
            self.assertIsNone(re.search(r'\.(tsx?|py|css|sql)\b|_', value), (key, value))

    def test_no_value_trips_the_sensitive_filter(self):
        import description_builder
        for key, value in self.load().items():
            self.assertFalse(description_builder._sensitive_text(value), (key, value))

    def test_main_screens_use_menu_labels(self):
        names = self.load()
        self.assertEqual(names['src/HomeContent.tsx'], 'tela Início')
        self.assertEqual(names['src/RecordsContent.tsx'], 'tela Registros')
        self.assertEqual(names['src/EquipamentosContent.tsx'], 'tela Equipamentos')
        self.assertEqual(names['src/TeamContent.tsx'], 'tela Equipe')
        self.assertEqual(names['connector/browser-extension/'], 'extensão do navegador')
        self.assertEqual(names['connector/'], 'agente do Windows')


if __name__ == '__main__':
    unittest.main()
