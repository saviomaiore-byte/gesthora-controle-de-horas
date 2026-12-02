import unittest

import readable_changes as rc


class JoinTests(unittest.TestCase):
    def test_join(self):
        self.assertEqual(rc.join_pt([]), '')
        self.assertEqual(rc.join_pt(['a']), 'a')
        self.assertEqual(rc.join_pt(['a', 'b']), 'a e b')
        self.assertEqual(rc.join_pt(['a', 'b', 'c']), 'a, b e c')


class CommitTests(unittest.TestCase):
    def test_prefix(self):
        self.assertEqual(rc.commit_subject('feat(ui): redesign Orbital'), 'redesign Orbital')
        self.assertEqual(rc.commit_subject('fix!: corrige x'), 'corrige x')
        self.assertEqual(rc.commit_subject('Ajusta menu'), 'Ajusta menu')
        self.assertEqual(rc.commit_subject('  chore: espaços  '), 'espaços')


class MigrationTests(unittest.TestCase):
    def test_sentence(self):
        sql = ('-- Equipamentos (23/11/2026): cadastro, situação,\n'
               '-- responsável e setor. Acesso exclusivo.\ncreate table x();')
        self.assertEqual(rc.migration_sentence(sql),
                         'Equipamentos (23/11/2026): cadastro, situação, responsável e setor.')
        self.assertEqual(rc.migration_sentence('begin;\n-- x'), '')
        self.assertEqual(rc.migration_sentence('--\n-- \ncreate'), '')
        self.assertLessEqual(len(rc.migration_sentence('-- ' + 'a' * 500)), 200)

    def test_sentence_without_period(self):
        self.assertEqual(rc.migration_sentence('-- Cria tabela x\nselect 1;'), 'Cria tabela x.')


class DescribeTests(unittest.TestCase):
    def test_names_categories_and_count(self):
        changed, db = rc.describe_changes(
            ['src/HomeContent.tsx', 'src/orbital.css', 'src/x.ts', 'src/y.ts',
             'tests/a.test.mjs', 'docs/n.md', 'supabase/migrations/2026_eq.sql'],
            {'src/HomeContent.tsx': 'tela Início'},
            {'supabase/migrations/2026_eq.sql': 'Equipamentos: cadastro.'})
        self.assertEqual(changed, 'tela Início, aparência do sistema, testes automáticos, '
                                  'documentação e 2 partes do sistema')
        self.assertEqual(db, 'Equipamentos: cadastro.')

    def test_categories_order_and_dedup(self):
        changed, _ = rc.describe_changes(
            ['package.json', 'a.scss', 'b.css', 'connector/test_x.py', 'README.md'], {}, {})
        self.assertEqual(changed, 'aparência do sistema, testes automáticos, documentação e configurações')

    def test_longest_prefix_and_case(self):
        names = {'connector/': 'agente do Windows',
                 'connector/browser-extension/': 'extensão do navegador'}
        self.assertEqual(rc.describe_changes(['Connector/browser-extension/a.js'], names, {})[0],
                         'extensão do navegador')
        self.assertEqual(rc.describe_changes(['connector/a.py', 'connector/b.py'], names, {})[0],
                         'agente do Windows')

    def test_backslash_paths(self):
        self.assertEqual(rc.describe_changes(['src\\HomeContent.tsx'],
                                             {'src/HomeContent.tsx': 'tela Início'}, {})[0],
                         'tela Início')

    def test_database_without_sentence(self):
        self.assertEqual(rc.describe_changes(['db/migrations/a.sql'], {}, {}),
                         ('', '1 mudança no banco de dados'))
        self.assertEqual(rc.describe_changes(['m/migrations/a.sql', 'm/migrations/b.sql'], {}, {})[1],
                         '2 mudanças no banco de dados')
        self.assertEqual(rc.describe_changes(['m/migrations/a.sql', 'm/migrations/b.sql'], {},
                                             {'m/migrations/a.sql': 'Cria x.'})[1],
                         'Cria x e 1 mudança no banco de dados.')

    def test_database_keeps_three_sentences_and_counts_the_rest(self):
        paths = [f'm/migrations/{n}.sql' for n in range(6)]
        sentences = {p: f'Frase {n}.' for n, p in enumerate(paths[:5])}
        self.assertEqual(rc.describe_changes(paths, {}, sentences)[1],
                         'Frase 0, Frase 1, Frase 2 e 3 mudanças no banco de dados.')

    def test_sql_outside_migrations_is_a_part(self):
        self.assertEqual(rc.describe_changes(['scripts/q.sql'], {}, {}), ('1 parte do sistema', ''))

    def test_single_part_and_empty(self):
        self.assertEqual(rc.describe_changes(['a.py'], {}, {})[0], '1 parte do sistema')
        self.assertEqual(rc.describe_changes([], {}, {}), ('', ''))


if __name__ == '__main__':
    unittest.main()
