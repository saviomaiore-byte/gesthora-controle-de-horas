import http.client
import json
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import web_agent_api as web

class LocalAPI(unittest.TestCase):
    def setUp(self):
        class Legacy(BaseHTTPRequestHandler):
            def do_POST(self): self.send_response(418); self.end_headers()
            def log_message(self,*args):pass
        class Auth:
            def __init__(self):self.prepared=False
            def status(self):return {'state':'unpaired','ok':False,'protocol':2}
            def prepare(self,user,device):self.prepared=True;return {'protocol':2,'attempt_id':'attempt','secret_hash':'hash'}
        self.auth=Auth()
        self.server=ThreadingHTTPServer(('127.0.0.1',0),web.make_web_handler(Legacy,self.auth,lambda token:'user' if token=='valid' else None, 'device',{'https://app.exemplo.com.br'}))
        threading.Thread(target=self.server.serve_forever,daemon=True).start()
        self.addCleanup(self.server.server_close);self.addCleanup(self.server.shutdown)

    def post(self,path='/v2/device/prepare',origin='https://app.exemplo.com.br',token='valid',body=None,host=None):
        client=http.client.HTTPConnection('127.0.0.1',self.server.server_port,timeout=3)
        headers={'Origin':origin,'Authorization':'Bearer '+token,'Content-Type':'application/json'}
        if host:headers['Host']=host
        client.request('POST',path,json.dumps({'consent':True} if body is None else body),headers)
        r=client.getresponse();data=r.read();result=(r.status,dict(r.getheaders()),data);client.close();return result

    def test_requires_origin_identity_and_consent(self):
        self.assertEqual(self.post(origin='https://evil.example')[0],403)
        self.assertEqual(self.post(origin='null')[0],403)
        self.assertEqual(self.post(token='wrong')[0],401)
        self.assertEqual(self.post(body={'consent':False})[0],400)
        self.assertFalse(self.auth.prepared)
        code,headers,data=self.post()
        self.assertEqual(code,200)
        self.assertEqual(headers['Access-Control-Allow-Origin'],'https://app.exemplo.com.br')
        self.assertEqual(json.loads(data)['protocol'],2)
        self.assertTrue(self.auth.prepared)

    def test_rejects_rebinding_and_large_nonobject_body(self):
        self.assertEqual(self.post(host='evil.example')[0],403)
        self.assertEqual(self.post(body=[])[0],400)
        self.assertEqual(self.post(body={'padding':'x'*4097})[0],413)
        self.assertFalse(self.auth.prepared)

    def test_legacy_path_preserved(self):
        self.assertEqual(self.post(path='/v1/pair')[0],418)

    def test_corrupt_local_state_returns_safe_error(self):
        def broken_status(): raise web.core.SafeError('corrupt')
        self.auth.status=broken_status
        code,headers,data=self.post()
        self.assertEqual(code,503)
        self.assertEqual(json.loads(data)['state'],'technicalError')

    def test_legacy_account_mismatch_has_structured_response(self):
        from unittest import mock
        # Exercise the real verifier and wrapper together, without any real state.
        import hour_counter_agent as agent
        with mock.patch.object(agent.core,'request',side_effect=[{'id':'user'},[{'id':'user'}]]), \
             mock.patch.object(agent.BROWSER_ACCESS_PATH.__class__,'exists',return_value=True), \
             mock.patch.object(agent.BROWSER_ACCESS_PATH.__class__,'read_bytes',return_value=b'ignored'), \
             mock.patch.object(agent,'unprotect',return_value=b'{"user_id":"other"}'):
            self.server.RequestHandlerClass=web.make_web_handler(self.server.RequestHandlerClass,self.auth,agent.verify_web_user,'device')
            code,headers,data=self.post()
        self.assertEqual(code,403)
        self.assertEqual(json.loads(data)['state'],'incompatibleAccount')

    def test_status_reports_real_sync_state_separately_from_connectivity(self):
        self.server.RequestHandlerClass=web.make_web_handler(self.server.RequestHandlerClass,self.auth,lambda token:'user','device',sync_state_provider=lambda:'pending')
        code,headers,data=self.post(path='/v2/device/status')
        self.assertEqual(code,200)
        self.assertEqual(json.loads(data)['sync_state'],'pending')
        self.assertFalse(json.loads(data)['ok'])

    def test_passive_review_is_limited_to_authenticated_device_owner(self):
        calls=[]
        self.auth.status=lambda:{'state':'active','user_id':'user','ok':True,'protocol':2}
        self.server.RequestHandlerClass=web.make_web_handler(
            self.server.RequestHandlerClass,self.auth,
            lambda token:'user' if token=='valid' else None,'device',
            passive_provider=lambda action,body:calls.append((action,body)) or {'periods':[]})
        path='/v2/device/passive-overlaps'
        self.assertEqual(self.post(path=path,token='wrong',body={'day':'2026-10-28'})[0],401)
        self.assertEqual(self.post(path=path,origin='https://evil.example',body={'day':'2026-10-28'})[0],403)
        code,_,data=self.post(path=path,body={'day':'2026-10-28'})
        self.assertEqual(code,200)
        self.assertEqual(json.loads(data)['periods'],[])
        self.assertEqual(calls[0][0],'list')
        self.assertEqual(self.post(path=path+'/choose',body={
            'day':'2026-10-28','id':1,'choice':'both'})[0],400)
        self.assertEqual(len(calls),1)

if __name__=='__main__':unittest.main()
