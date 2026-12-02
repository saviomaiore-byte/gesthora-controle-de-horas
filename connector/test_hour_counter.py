import datetime as dt
import contextlib
import io
import unittest
from unittest.mock import patch
import hour_counter as hc

BASE = hc.timestamp('2026-09-18T12:00:00Z')


def event(offset, seconds, **data):
    return {'timestamp': hc.iso(BASE + offset), 'duration': seconds, 'data': data}


class CounterTests(unittest.TestCase):
    def run_rows(self, windows=None, afk=None, browsers=None):
        return hc.summarize(
            windows if windows is not None else [event(0, 120, app='msedge.exe')],
            afk if afk is not None else [event(0, 120, status='not-afk')],
            browsers or {}, BASE, BASE + 120)

    def test_foreground_and_afk_intersection(self):
        rows = self.run_rows(afk=[event(10, 20, status='not-afk'), event(30, 90, status='afk')])
        self.assertEqual(sum(r['active_seconds'] for r in rows), 20)

    def test_pactum_id_and_privacy(self):
        url = f'https://lovable.dev/projects/{hc.PACTUM}?view=codeEditor&secret=never-upload'
        rows = self.run_rows(browsers={'edge': [event(0, 120, url=url, title='confidential')]})
        self.assertTrue(all(r['project_hint'] == 'Pactum Logista Hub' for r in rows))
        self.assertNotIn('secret', str(rows))
        self.assertIn('confidential', str(rows))

    def test_wrong_browser_bucket_not_matched(self):
        rows = self.run_rows(browsers={'chrome': [event(0, 120, url=f'https://lovable.dev/projects/{hc.PACTUM}')]})
        self.assertTrue(all(r['project_hint'] == 'A classificar' for r in rows))

    def test_background_browser_not_assigned(self):
        rows = self.run_rows(windows=[event(0, 120, app='ChatGPT.exe')], browsers={
            'edge': [event(0, 120, url=f'https://lovable.dev/projects/{hc.PACTUM}')]})
        self.assertTrue(all(r['project_hint'] == 'A classificar' for r in rows))

    def test_duplicate_window_intervals_never_double_count(self):
        rows = self.run_rows(windows=[event(0, 90, app='msedge.exe'), event(30, 90, app='msedge.exe')])
        self.assertEqual(sum(r['active_seconds'] for r in rows), 60)

    def test_mixed_tools_same_minute_keep_separate_seconds(self):
        rows = self.run_rows(browsers={'edge': [
            event(0, 30, url=f'https://lovable.dev/projects/{hc.PACTUM}'),
            event(30, 90, url='https://unknown.example/private')]})
        self.assertEqual(len(rows), 3)
        self.assertEqual(sum(r['active_seconds'] for r in rows), 120)
        self.assertEqual(sum(r['active_seconds'] for r in rows if r['project_hint']=='Pactum Logista Hub'),30)
        self.assertEqual(sum(r['active_seconds'] for r in rows if r['context_label']=='unknown.example'),90)

    def test_missing_afk_and_lock_and_private_excluded(self):
        self.assertEqual(self.run_rows(afk=[]), [])
        self.assertEqual(self.run_rows(windows=[event(0, 120, app='LockApp.exe')]), [])
        self.assertEqual(self.run_rows(browsers={'edge': [event(0, 120, incognito=True)]}), [])

    def test_conflicting_afk_is_conservative(self):
        rows = self.run_rows(afk=[event(0, 120, status='not-afk'), event(0, 120, status='afk')])
        self.assertEqual(rows, [])

    def test_boundaries_and_subseconds(self):
        rows = self.run_rows(windows=[event(-50, 80.25, app='msedge.exe')])
        self.assertEqual(sum(r['active_seconds'] for r in rows), 30.25)

    def test_untrusted_hosts_and_paths(self):
        for url in [f'https://lovable.dev.evil.test/projects/{hc.PACTUM}',
                    f'https://lovable.dev/projects/{hc.PACTUM}-other',
                    'https://other.example/?title=Pactum Logista Hub']:
            self.assertEqual(hc.classify(url), 'A classificar')

    def test_collect_does_not_contact_remote_services(self):
        seen = []
        def fake_request(url):
            seen.append(url)
            if url.endswith('/buckets/'):
                return {f'{prefix}_PC': {'hostname': 'PC'} for prefix in
                        ['aw-watcher-window', 'aw-watcher-afk', 'aw-watcher-web-edge']}
            if 'watcher-window' in url:
                return [event(0, 120, app='msedge.exe')]
            if 'watcher-afk' in url:
                return [event(0, 120, status='not-afk')]
            return [event(0, 120, url=f'https://lovable.dev/projects/{hc.PACTUM}')]
        output = io.StringIO()
        with patch.object(hc, 'request', side_effect=fake_request), contextlib.redirect_stdout(output):
            hc.collect(dt.date(2026, 9, 18), 'pc', diagnose=True)
        self.assertTrue(all(url.startswith('http://127.0.0.1:5600/') for url in seen))
        self.assertIn('FIM DO DIAGNÓSTICO', output.getvalue())
        self.assertNotIn(hc.PACTUM, output.getvalue())
        self.assertNotIn('https://lovable', output.getvalue())

    def test_diagnostics_distinguish_matching_from_minute_grouping(self):
        report = {}
        rows = hc.summarize([event(0, 60, app='msedge.exe')],
                            [event(0, 60, status='not-afk')], {'edge': [
                                event(0, 30, url=f'https://lovable.dev/projects/{hc.PACTUM}'),
                                event(30, 30, url='https://example.test')]}, BASE, BASE + 60, report)
        self.assertEqual(report['Pactum reconhecido antes de agrupar (s)'], 30)
        self.assertEqual(report['Pactum após agrupar (s)'], 30)
        self.assertEqual(report['Minutos com Pactum e outro contexto'], 1)
        self.assertEqual(sum(r['active_seconds'] for r in rows), 60)

    def test_site_domain_without_path_or_title(self):
        rows = self.run_rows(browsers={'edge': [event(0,120,url='https://supabase.com/dashboard/project/secret?token=private',title='Client secret')]})
        self.assertEqual({r['context_label'] for r in rows},{'Client secret'})
        self.assertTrue(all(r['context_key']=='site:supabase.com' for r in rows))
        self.assertIn('secret',str(rows))
        self.assertNotIn('https://supabase.com',str(rows))
        self.assertNotIn('/dashboard',str(rows))
        self.assertNotIn('token=private',str(rows))

    def test_ai_conversations_get_separate_private_contexts(self):
        rows = self.run_rows(browsers={'edge': [
            event(0,60,url='https://chatgpt.com/c/secret-one',title='Desenvolvendo Projeto GestHora - ChatGPT'),
            event(60,60,url='https://chatgpt.com/c/secret-two',title='Mensagem sobre acesso ao Outlook - ChatGPT')]})
        self.assertEqual(len({r['context_key'] for r in rows}), 2)
        self.assertTrue(all(r['context_key'].startswith('app:chatgpt.exe:') for r in rows))
        self.assertEqual({r['context_label'] for r in rows}, {
            'Desenvolvendo Projeto GestHora - GPT',
            'Mensagem sobre acesso ao Outlook - GPT'})
        self.assertNotIn('secret-one', str(rows))
        self.assertNotIn('secret-two', str(rows))
        self.assertEqual(sum(r['active_seconds'] for r in rows),120)

    def test_conv_id_separates_conversations_sharing_the_same_title(self):
        first = hc.ai_conversation_context('https://claude.ai', 'Revisão de contrato',
                                            conv_id='a' * 20)
        second = hc.ai_conversation_context('https://claude.ai', 'Revisão de contrato',
                                             conv_id='b' * 20)
        self.assertIsNotNone(first)
        self.assertIsNotNone(second)
        self.assertNotEqual(first[0], second[0])
        self.assertEqual(first[1], second[1])

    def test_conv_id_is_ignored_when_url_already_has_a_conversation_id(self):
        from_url = hc.ai_conversation_context(
            'https://claude.ai/chat/url-id', 'Revisão de contrato', conv_id='a' * 20)
        same_url_other_conv_id = hc.ai_conversation_context(
            'https://claude.ai/chat/url-id', 'Revisão de contrato', conv_id='b' * 20)
        self.assertEqual(from_url[0], same_url_other_conv_id[0])

    def test_claude_and_desktop_conversation_titles(self):
        web = self.run_rows(browsers={'edge': [
            event(0,120,url='https://claude.ai/chat/private-id',title='Redesign da ferramenta tributária - Claude')]})
        desktop = self.run_rows(windows=[event(0,120,app='ChatGPT.exe',title='Analisar integração do Outlook - ChatGPT')])
        self.assertEqual({r['context_label'] for r in web}, {'Redesign da ferramenta tributária - Claude'})
        self.assertTrue(all(r['context_key'].startswith('app:claude.exe:') for r in web))
        self.assertEqual({r['context_label'] for r in desktop}, {'Analisar integração do Outlook - GPT'})
        self.assertTrue(all(r['context_key'].startswith('app:chatgpt.exe:') for r in desktop))

    def test_desktop_app_has_own_context(self):
        rows = self.run_rows(windows=[event(0,120,app='ChatGPT.exe')])
        self.assertEqual({r['context_label'] for r in rows},{'ChatGPT'})
        self.assertTrue(all(r['context_key']=='app:chatgpt.exe' for r in rows))

    def test_document_apps_get_separate_contexts_by_title(self):
        rows = self.run_rows(windows=[
            event(0, 60, app='EXCEL.EXE', title='Orcamento2026.xlsx - Excel'),
            event(60, 60, app='EXCEL.EXE', title='ContratoClienteX.xlsx - Excel')])
        self.assertEqual(len({r['context_key'] for r in rows}), 2)
        self.assertTrue(all(r['context_key'].startswith('app:excel.exe:') for r in rows))
        self.assertEqual({r['context_label'] for r in rows}, {
            'Orcamento2026.xlsx - Excel', 'ContratoClienteX.xlsx - Excel'})
        self.assertEqual(sum(r['active_seconds'] for r in rows), 120)

    def test_document_without_usable_title_falls_back_to_app(self):
        rows = self.run_rows(windows=[event(0, 120, app='EXCEL.EXE')])
        self.assertEqual({r['context_key'] for r in rows}, {'app:excel.exe'})
        self.assertEqual({r['context_label'] for r in rows}, {'Excel'})

    def test_vscode_workspaces_get_separate_contexts(self):
        rows = self.run_rows(windows=[
            event(0, 60, app='Code.exe', title='app.py - hour-counter - Visual Studio Code'),
            event(60, 60, app='Code.exe', title='main.go - outro-projeto - Visual Studio Code')])
        self.assertEqual(len({r['context_key'] for r in rows}), 2)
        self.assertTrue(all(r['context_key'].startswith('app:code.exe:') for r in rows))
        self.assertEqual({r['context_label'] for r in rows}, {
            'hour-counter - Visual Studio Code', 'outro-projeto - Visual Studio Code'})

    def test_vscode_without_workspace_falls_back_to_app(self):
        rows = self.run_rows(windows=[event(0, 120, app='Code.exe', title='Visual Studio Code')])
        self.assertEqual({r['context_key'] for r in rows}, {'app:code.exe'})


    def test_privacy_notice_matches_payload(self):
        notice = ' '.join(hc.SYNC_NOTICE).lower()
        for included in ('duração ativa', 'aplicativo', 'domínio', 'título da aba', 'projeto sugerido',
                         'assunto de commits', 'nomes de arquivos alterados'):
            self.assertIn(included, notice)
        for excluded in ('url completa', 'texto digitado', 'teclas', 'capturas de tela', 'conteúdo da página'):
            self.assertIn(excluded, notice)

    def test_local_and_published_hour_counter_share_context(self):
        rows = self.run_rows(browsers={'edge': [
            event(0, 60, url='http://localhost:5173/minha-conta', title='GestHora'),
            event(60, 60, url='https://app.exemplo.com.br/minha-conta',
                  title='GestHora')]})
        self.assertEqual({r['context_key'] for r in rows}, {'project:hour-counter'})
        self.assertEqual(sum(r['active_seconds'] for r in rows), 120)
        self.assertEqual(hc.canonical_context_key('site:localhost', 'Outra aplicação'), 'site:localhost')
        self.assertEqual(hc.canonical_context_key('site:claude.ai', 'Claude'), 'app:claude.exe')
        self.assertEqual(hc.canonical_context_key('site:cursor.com', 'Cursor'), 'app:cursor.exe')
        self.assertEqual(hc.canonical_context_key('site:chatgpt.com', 'ChatGPT'), 'app:chatgpt.exe')

    def test_pactum_preview_and_editor_share_context(self):
        rows = self.run_rows(browsers={'edge': [
            event(0, 60, url=f'https://lovable.dev/projects/{hc.PACTUM}', title='Pactum Logista Hub'),
            event(60, 60, url='https://preview--logistica-pactum.lovable.app/', title='Pactum Logística')]})
        self.assertEqual({r['context_key'] for r in rows}, {'project:pactum'})
        self.assertEqual(sum(r['active_seconds'] for r in rows), 120)

    def test_search_and_installer_noise_are_excluded(self):
        rows = self.run_rows(browsers={'edge': [
            event(0, 60, url='https://www.bing.com/search?q=example', title='example - Pesquisar'),
            event(60, 60, url='https://supabase.com/dashboard', title='Supabase')]})
        self.assertEqual({r['context_key'] for r in rows}, {'site:supabase.com'})
        self.assertEqual(sum(r['active_seconds'] for r in rows), 60)
        self.assertEqual(self.run_rows(windows=[event(0, 120, app='ChatGPTInstaller.exe')]), [])


class RequestErrorTests(unittest.TestCase):
    """O motivo de uma recusa precisa chegar ao log sem vazar dados da atividade."""

    def http_error(self, status, body):
        import urllib.error
        return urllib.error.HTTPError('https://x/rest/v1/rpc/f', status, 'Bad Request', {}, io.BytesIO(body))

    def request_failing_with(self, error):
        opener = unittest.mock.Mock()
        opener.open.side_effect = error
        with patch.object(hc.urllib.request, 'build_opener', return_value=opener), \
             self.assertRaises(hc.SafeError) as raised:
            hc.request('https://x/rest/v1/rpc/f', {'a': 1})
        return str(raised.exception)

    def test_business_rule_rejection_shows_server_reason(self):
        msg = self.request_failing_with(self.http_error(
            400, b'{"code":"P0001","message":"Coleta expirada","details":null,"hint":null}'))
        self.assertIn('Falha HTTP 400', msg)
        self.assertIn('P0001: Coleta expirada', msg)

    def test_other_database_errors_show_code_but_never_message_or_details(self):
        body = (b'{"code":"23505","message":"duplicate key value violates unique constraint",'
                b'"details":"Key (context_label)=(Banco do cliente secreto) already exists."}')
        msg = self.request_failing_with(self.http_error(409, body))
        self.assertIn('Falha HTTP 409', msg)
        self.assertIn('23505', msg)
        self.assertNotIn('secreto', msg)
        self.assertNotIn('duplicate key', msg)

    def test_unreadable_or_huge_error_body_falls_back_to_status_only(self):
        for body in (b'<html>gateway</html>', b'{"code":"P0001","message":"' + b'x' * 500 + b'"}'):
            msg = self.request_failing_with(self.http_error(400, body))
            self.assertIn('Falha HTTP 400', msg)
            self.assertNotIn('xxxxxxxxxx', msg)


if __name__ == '__main__':
    unittest.main()

