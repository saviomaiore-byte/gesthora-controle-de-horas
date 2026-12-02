import datetime as dt
import unittest

import description_builder as db

BRT = dt.timezone(dt.timedelta(hours=-3))
DAY = dt.datetime(2026, 11, 23, 7, 35, tzinfo=BRT)


def piece(title, seconds, offset=0, key='site:portal.test', label='Portal X', app='Edge', url=''):
    start = DAY + dt.timedelta(seconds=offset)
    return db.Piece(start, start + dt.timedelta(seconds=seconds), seconds, key, label, app, url, title)


def one(*pieces, registered=None):
    rows = db.build(list(pieces), registered or {})
    assert len(rows) == 1, rows
    return rows[0]


class CleanTests(unittest.TestCase):
    def test_browser_suffix_counter_and_marker(self):
        self.assertEqual(db.clean_title('(3) ● Notas - Trabalho - Microsoft​ Edge', 'Edge'), 'Notas')

    def test_newline_and_html_stay_plain_on_one_line(self):
        self.assertEqual(db.clean_title('a\n<b>x</b>', 'Edge'), 'a <b>x</b>')

    def test_more_pages_suffix(self):
        self.assertEqual(db.clean_title(
            'Pedido e mais 4 páginas - Pessoal - Microsoft​ Edge', 'Edge'), 'Pedido')

    def test_generic_program_name_is_empty(self):
        for raw in ('explorer.exe', 'Explorer', 'Edge'):
            self.assertEqual(db.clean_title(raw, raw), '')
        self.assertEqual(db.clean_title('explorer.exe', 'explorer.exe'), '')

    def test_document_dash_is_kept(self):
        self.assertEqual(db.clean_title('Contrato - Cliente X.docx - Word', 'Word'),
                         'Contrato - Cliente X.docx')

    def test_parameters_and_long_identifiers_are_removed(self):
        self.assertEqual(db.clean_title('Nota?id=1&t=abc', 'Edge'), 'Nota')
        self.assertEqual(db.clean_title('Painel 762e2666feed59bc2ae4762e2666feed', 'Edge'), 'Painel')

    def test_mask(self):
        self.assertEqual(db.mask('a@b.com 123.456.789-09 12.345.678/0001-90 (11) 98888-7777'),
                         '[e-mail] [doc] [doc] [telefone]')
        self.assertEqual(db.mask('NF 1234'), 'NF 1234')
        self.assertEqual(db.mask('12345678909 12345678000190'), '[doc] [doc]')


class PrivacyTests(unittest.TestCase):
    """Achados da revisão independente de 24/11/2026."""

    def test_phone_formats(self):
        for raw in ('11 988887777', '(11) 98888 7777', '+5511988887777', '+55 11 98888.7777',
                    '11988887777', '(11) 3333-4444', '11 3333-4444', '3333-4444'):
            self.assertEqual(db.mask(raw), '[telefone]', raw)

    def test_document_formats(self):
        for raw in ('123 456 789 09', '123.456.789/09', '123.456.789-00', '12345678909',
                    '12 345 678 0001 90', '12.ABC.345/01DE-35', '12ABC34501DE35', '12345678000190',
                    '3524' * 11, ' '.join(['3524'] * 11)):
            self.assertEqual(db.mask(raw), '[doc]', raw)

    def test_work_numbers_are_kept(self):
        for raw in ('Contrato 11 2024-2025', 'NF 10 2024-0001', 'Período 01 2025-2026',
                    'Pedido 12345678901', 'NF 1234', 'RELATORIOSET26', 'Competência 11/2026'):
            self.assertEqual(db.mask(raw), raw)

    def test_invisible_characters_do_not_bypass(self):
        self.assertEqual(one(piece('Whats\u200bApp Maria', 600))['detail'], '')
        self.assertEqual(one(piece('Caixa Econo\u0302mica', 600))['detail'], '')
        for ch in '\xad\u2060\u202a':
            self.assertEqual(db.mask(db.clean_title(f'123.456{ch}.789-09', 'Edge')), '[doc]')

    def test_personal_apps_by_process(self):
        for exe in ('discord', 'signal', 'skype', 'slack', 'whatsapp', 'telegram', 'keepass',
                    'dashlane', 'nordpass', 'enpass', 'protonpass'):
            row = one(piece('@Maria Souza', 600, key=f'app:{exe}.exe', label='@Maria Souza', app=exe))
            self.assertEqual((row['title'], row['detail']), ('', ''), exe)
            row = one(piece('@Maria', 600, key=f'app:{exe}.exe:abc123', label='@Maria', app=exe))
            self.assertEqual((row['title'], row['detail']), ('', ''), exe)

    def test_personal_sites_by_host_including_subdomains(self):
        for host in ('www2.bancobrasil.com.br', 'bancobrasil.com.br', 'linkedin.com', 'x.com', 'threads.net',
                     'mercadopago.com.br', 'app.picpay.com', 'c6bank.com.br', 'btgpactual.com', 'safra.com.br',
                     'xpi.com.br', 'pagbank.com.br', 'caixa.gov.br', 'itau.com.br', 'app.slack.com',
                     'discord.com', 'web.telegram.org', 'mail.proton.me'):
            row = one(piece('BB – Conta 1234-5 Joao', 600, key=f'site:{host}', label='Conta Joao'))
            self.assertEqual((row['title'], row['detail']), ('', ''), host)

    def test_host_match_is_exact_not_substring(self):
        row = one(piece('Nota', 600, key='site:portalx.com', label='Nota'))
        self.assertIn('Nota', row['detail'])

    def test_passwords_inside_names(self):
        for raw in ('senha_wifi.xlsx', 'Minha Senha123', 'SENHAS clientes', 'password-list.txt', 'ItaúBBA',
                    'Gerenciador CAIXA'):
            self.assertEqual(one(piece(raw, 600))['detail'], '', raw)

    def test_teams_chat_is_hidden_but_meeting_is_kept(self):
        self.assertEqual(one(piece('Chat | Maria Souza | Microsoft Teams', 600))['detail'], '')
        self.assertEqual(one(piece('Bate-papo | Maria | Microsoft Teams', 600))['detail'], '')
        self.assertIn('Fechamento', one(piece('Reunião Fechamento | Microsoft Teams', 600))['detail'])

    def test_bank_name_in_a_work_file_is_kept(self):
        self.assertIn('Conciliação Bradesco.xlsx', one(piece('Conciliação Bradesco.xlsx', 600))['detail'])
        self.assertIn('Extrato Itaú 10-2026.pdf', one(piece('Extrato Itaú 10-2026.pdf', 600))['detail'])

    def test_sensitive_url_also_blanks_the_label(self):
        row = one(piece('Trocar credencial de Maria', 600, label='Trocar credencial de Maria',
                        url='https://exemplo.com/senha'))
        self.assertEqual((row['title'], row['detail']), ('', ''))

    def test_label_cut_in_the_middle_of_personal_data(self):
        label = 'x' * 148 + ' 123.456.789'
        row = one(piece('A', 300, label=label), piece('B', 300, 300, label=label))
        self.assertNotIn('123.456', row['title'])


class BuildTests(unittest.TestCase):
    def test_five_minute_floor(self):
        self.assertEqual(db.build([piece('A', 299)], {}), [])
        self.assertEqual(len(db.build([piece('A', 300)], {})), 1)

    def test_subject_needs_sixty_percent(self):
        self.assertEqual(one(piece('A', 590), piece('B', 410, 590))['title'], 'Portal X')
        self.assertEqual(one(piece('A', 600), piece('B', 400, 600))['title'], 'Portal X – A')

    def test_label_equal_to_subject_is_not_repeated(self):
        self.assertEqual(one(piece('Portal X', 600))['title'], 'Portal X')

    def test_label_is_cleaned_and_masked(self):
        self.assertEqual(one(piece('A', 300, label='a@b.com - Painel'), piece('B', 300, 300,
                             label='a@b.com - Painel'))['title'], '[e-mail] - Painel')

    def test_nine_items_become_eight_and_others(self):
        row = one(*[piece(f'Tela {i}', 120 + i, i * 200) for i in range(9)])
        lines = [x for x in row['detail'].split('\n') if x.startswith('- ')]
        self.assertEqual(len(lines), 9)
        self.assertTrue(lines[-1].startswith('- outros ('))

    def test_items_under_a_minute_go_to_others(self):
        row = one(piece('A', 400), piece('B', 59, 400), piece('C', 59, 500))
        self.assertIn('- outros (2 min)', row['detail'])
        self.assertNotIn('B', row['detail'])

    def test_same_clean_title_is_summed(self):
        row = one(piece('(1) A', 180), piece('(2) A', 180, 200))
        self.assertEqual(row['detail'].count('- A (6 min)'), 1)

    def test_sensitive_titles_never_appear(self):
        for name in ('WhatsApp Web', 'Nubank', 'Bitwarden'):
            row = one(piece(name, 400), piece('A', 300, 400))
            self.assertNotIn(name.split()[0].lower(), (row['title'] + row['detail']).lower())

    def test_sensitive_context_has_neither_label_nor_detail(self):
        row = one(piece('WhatsApp', 600, key='site:web.whatsapp.com', label='(2) Maria'))
        self.assertEqual((row['title'], row['detail']), ('', ''))

    def test_sensitive_label_is_not_used_as_title(self):
        row = one(piece('Saldo', 600, label='Nubank - Conta'))
        self.assertNotIn('nubank', row['title'].lower())

    def test_only_generic_titles_leave_detail_empty(self):
        self.assertEqual(one(piece('explorer.exe', 600, key='app:explorer.exe',
                                   label='explorer.exe', app='explorer.exe'))['detail'], '')

    def test_limits(self):
        row = one(*[piece(f'{i} ' + 'x ' * 200, 61, i * 70) for i in range(60)])
        self.assertLessEqual(len(row['title']), 160)
        self.assertLessEqual(len(row['detail']), 2000)
        self.assertTrue(one(piece('y ' * 200, 600))['title'])

    def test_header_separates_duration_and_period(self):
        row = one(piece('A', 5000), piece('A', 820, 33180 - 820))
        self.assertTrue(row['detail'].startswith('97 min, entre 07:35 e 16:48\n'), row['detail'])

    def test_resumed_after_registration_counts_only_new_time(self):
        cut = DAY + dt.timedelta(seconds=400)
        row = one(piece('Antes', 300), piece('A', 800, 0), registered={'site:portal.test': cut})
        self.assertEqual(row['covered_from'], cut.isoformat())
        self.assertAlmostEqual(row['active_seconds'], 400, places=3)
        self.assertNotIn('Antes', row['detail'])

    def test_no_registration_covers_the_whole_day(self):
        self.assertIsNone(one(piece('A', 600))['covered_from'])

    def test_period_is_in_brasilia_time_even_for_utc_events(self):
        p = piece('A', 600)
        utc = p._replace(start=p.start.astimezone(dt.timezone.utc), end=p.end.astimezone(dt.timezone.utc))
        self.assertIn('entre 07:35 e 07:45', one(utc)['detail'])

    def test_database_work_is_not_treated_as_bank(self):
        self.assertIn('Banco de dados', one(piece('Banco de dados - Supabase', 600))['detail'])

    def test_site_with_many_pages_uses_the_site_not_the_last_page(self):
        pages = [piece(f'Página {i}', 120, i * 120, key='site:www.github.com', label=f'Página {i}') for i in range(4)]
        self.assertEqual(one(*pages)['title'], 'github.com')

    def test_dominant_page_replaces_the_last_page_label(self):
        row = one(piece('Contrato', 600, 0, label='Contatos'), piece('Contatos', 100, 600, label='Contatos'))
        self.assertEqual(row['title'], 'Contrato')

    def test_subject_already_containing_the_label_is_not_repeated(self):
        row = one(piece('Tarefa A - PROJ', 600, key='app:code.exe:1', label='PROJ', app='Code'))
        self.assertEqual(row['title'], 'Tarefa A - PROJ')

    def test_label_already_containing_the_subject_is_not_repeated(self):
        row = one(piece('Redesign', 600, key='app:claude.exe:1', label='Redesign - Claude', app='App'))
        self.assertEqual(row['title'], 'Redesign - Claude')

    def test_empty(self):
        self.assertEqual(db.build([], {}), [])


def code(title='DayDashboard.tsx - GestHora', seconds=900, offset=0):
    return piece(title, seconds, offset, key='app:code.exe:abc', label='GestHora - Visual Studio Code',
                 app='Visual Studio Code')


def with_evidence(evidence, *pieces):
    calls = []

    def provider(key, label, first, last):
        calls.append((key, label, first, last))
        return evidence

    rows = db.build(list(pieces), {}, provider)
    assert len(rows) == 1, rows
    return rows[0], calls


class EvidenceTests(unittest.TestCase):
    def test_without_evidence_unchanged(self):
        pieces = [code(), code('orbital.css - GestHora', 400, 900)]
        expected = db.build(pieces, {})
        self.assertEqual(db.build(pieces, {}, None), expected)
        self.assertEqual(db.build(pieces, {}, lambda *a: None), expected)

    def test_provider_receives_context_and_period(self):
        _, calls = with_evidence(None, code())
        self.assertEqual(calls, [('app:code.exe:abc', 'GestHora - Visual Studio Code',
                                  DAY, DAY + dt.timedelta(seconds=900))])

    def test_report_lines_and_title(self):
        evidence = db.Evidence('GestHora', ['redesign Orbital e tela de Equipamentos', 'alinha migrações'],
                               'tela Início e aparência do sistema', 'Equipamentos: cadastro.', {})
        row, _ = with_evidence(evidence, code())
        self.assertEqual(row['title'], 'Redesign Orbital e tela de Equipamentos · GestHora')
        lines = row['detail'].splitlines()
        self.assertEqual(lines[0], '15 min, entre 07:35 e 07:50')
        self.assertEqual(lines[1:], [
            'Concluído:',
            '- Redesign Orbital e tela de Equipamentos',
            '- Alinha migrações',
            'Em andamento: tela Início e aparência do sistema.',
            'Banco de dados: Equipamentos: cadastro.'])

    def test_one_commit_stays_on_one_line(self):
        row, _ = with_evidence(db.Evidence('P', ['corrige menu'], '', '', {}), code())
        self.assertEqual(row['detail'].splitlines()[1:], ['Concluído: Corrige menu.'])

    def test_long_commit_is_clipped(self):
        row, _ = with_evidence(db.Evidence('P', ['a ' * 120, 'b'], '', '', {}), code())
        bullet = row['detail'].splitlines()[2]
        self.assertLessEqual(len(bullet), 2 + 140)
        self.assertTrue(bullet.endswith('…'))

    def test_database_line_gets_a_period(self):
        row, _ = with_evidence(db.Evidence('P', [], '', '1 mudança no banco de dados', {}), code())
        self.assertIn('Banco de dados: 1 mudança no banco de dados.', row['detail'].splitlines())

    def test_changed_only_keeps_window_title(self):
        plain = one(code())
        row, _ = with_evidence(db.Evidence('P', [], '2 partes do sistema', '', {}), code())
        self.assertEqual(row['title'], plain['title'])
        self.assertIn('Em andamento: 2 partes do sistema.', row['detail'].splitlines())
        self.assertFalse([x for x in row['detail'].splitlines() if x.startswith('- ')])

    def test_saved_and_opened_verbs(self):
        pieces = [piece('Apuração ICMS.xlsx - Excel', 600, key='app:excel.exe:1', label='Excel', app='Excel'),
                  piece('Extrato.pdf - Excel', 300, 600, key='app:excel.exe:1', label='Excel', app='Excel')]
        row, _ = with_evidence(db.Evidence('', [], '', '', {'apuração icms.xlsx': 'Salvou',
                                                            'extrato.pdf': 'Consultou'}), *pieces)
        lines = row['detail'].splitlines()
        self.assertIn('- Salvou Apuração ICMS.xlsx (10 min)', lines)
        self.assertIn('- Consultou Extrato.pdf (5 min)', lines)

    def test_evidence_is_masked_and_filtered(self):
        evidence = db.Evidence('GestHora', ['envia 529.982.247-25 para x@y.com', 'troca senha do portal'],
                               '', '', {})
        row, _ = with_evidence(evidence, code())
        self.assertEqual(row['title'], 'Envia [doc] para [e-mail] · GestHora')
        self.assertIn('Concluído: Envia [doc] para [e-mail].', row['detail'].splitlines())
        self.assertNotIn('senha', row['detail'].lower())

    def test_all_commits_filtered_falls_back(self):
        plain = one(code())
        row, _ = with_evidence(db.Evidence('GestHora', ['troca senha do portal'], '', '', {}), code())
        self.assertEqual(row, plain)

    def test_internal_ids_are_masked(self):
        evidence = db.Evidence('P', [], '', 'Causa no perfil 098a94c9-3eba-4767-a958-556a82291869 de ontem', {})
        row, _ = with_evidence(evidence, code())
        self.assertIn('Banco de dados: Causa no perfil [id] de ontem.', row['detail'].splitlines())
        self.assertEqual(db.mask('id 098A94C9-3EBA-4767-A958-556A82291869'), 'id [id]')

    def test_evidence_error_falls_back(self):
        def broken(*_):
            raise RuntimeError('x')
        self.assertEqual(db.build([code()], {}, broken), db.build([code()], {}))

    def test_max_five_commits(self):
        row, _ = with_evidence(db.Evidence('P', [f'c{i}' for i in range(7)], '', '', {}), code())
        lines = row['detail'].splitlines()
        self.assertEqual(lines[1:], ['Concluído:', '- C0', '- C1', '- C2', '- C3', '- C4'])

    def test_personal_context_ignores_evidence(self):
        pieces = [piece('WhatsApp', 600, key='site:web.whatsapp.com', label='(2) Maria')]
        row, _ = with_evidence(db.Evidence('X', ['feat'], 'algo', '', {}), *pieces)
        self.assertEqual((row['title'], row['detail']), ('', ''))

    def test_title_limit_with_commit(self):
        row, _ = with_evidence(db.Evidence('P', ['x ' * 200], '', '', {}), code())
        self.assertLessEqual(len(row['title']), 160)


if __name__ == '__main__':
    unittest.main()
