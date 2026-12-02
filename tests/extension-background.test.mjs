import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import vm from 'node:vm';
const source=readFileSync(new URL('../connector/browser-extension/background.js',import.meta.url),'utf8');
async function setup(values={},offline=false,refreshResponse=null,pairResponse=null){
 const state=structuredClone(values),requests=[];const event={addListener(){}};
 const chrome={storage:{local:{get:async keys=>Object.fromEntries((Array.isArray(keys)?keys:[keys]).map(k=>[k,state[k]])),set:async v=>Object.assign(state,v),remove:async k=>{for(const key of (Array.isArray(k)?k:[k]))delete state[key]}}},action:{setBadgeBackgroundColor:async()=>{},setBadgeText:async()=>{},setTitle:async()=>{},onClicked:event},tabs:{onActivated:event,onUpdated:event,onRemoved:event,query:async()=>[],get:async()=>({id:1})},windows:{get:async()=>({focused:true,state:'normal'}),onFocusChanged:event},alarms:{create(){},onAlarm:event},runtime:{onMessage:event,onMessageExternal:{listener:null,addListener(fn){this.listener=fn}},onInstalled:event,onStartup:event}};
 const ctx=vm.createContext({chrome,navigator:{userAgent:'Edg/'},URL,crypto,TextEncoder,AbortSignal,onMessageExternalHandler:(...args)=>chrome.runtime.onMessageExternal.listener(...args),fetch:async(url,options)=>{requests.push({url,options});if(offline)throw Error('offline');
  if(url.endsWith('/v1/pair')&&pairResponse){return {ok:pairResponse.ok!==false,status:pairResponse.status||(pairResponse.ok===false?403:200),json:async()=>pairResponse.body||{}}}
  return {ok:true,json:async()=>url.includes('/auth/v1/token')?(refreshResponse||{}):url.endsWith('/v1/pair')?({pairing_token:'issued-locally'}):url.endsWith('/v1/collection-gaps')?({collection_state:'incomplete',gaps:[{id:'gap-1'}]}):({device:'PC',state:'connected'})}}});
 vm.runInContext(source,ctx);await vm.runInContext('flushPending()',ctx);requests.length=0;
 return {state,requests,run:s=>vm.runInContext(s,ctx)};
}
const tab=JSON.stringify({active:true,url:'https://example.com/private?secret=1',title:'Test'});
test('no consent prevents startup flush, capture and connection without deleting queue',async()=>{const x=await setup({pairingToken:'old',pendingEvents:[{event_id:'keep'}]});assert.equal(x.state.pendingEvents.length,1);await x.run(`publish(${tab})`);const status=await x.run('verifyConnection()');assert.equal(x.requests.length,0);assert.equal(x.state.pendingEvents[0].event_id,'keep');assert.equal(status.paired,true);assert.equal(status.privacyConsent,false)});
test('consented capture stores full path without query or fragment',async()=>{const x=await setup({pairingToken:'old',privacyConsent:true,privacyConsentVersion:3});await x.run(`publish(${tab})`);assert.equal(x.requests.length,1);const payload=JSON.parse(x.requests[0].options.body);assert.equal(payload.host,'example.com');assert.equal(payload.source_url,'https://example.com/private');assert.equal(JSON.stringify(payload).includes('secret=1'),false);assert.equal(x.state.pendingEvents.length,0)});

test('AI conversation capture preserves the path and omits query or fragment',async()=>{
 const x=await setup({pairingToken:'old',privacyConsent:true,privacyConsentVersion:3});
 const aiTab=JSON.stringify({active:true,url:'https://claude.ai/chat/super-secret-id',title:'Revisão de contrato'});
 await x.run(`publish(${aiTab})`);
 const payload=JSON.parse(x.requests[0].options.body);
 assert.equal(payload.host,'claude.ai');
 assert.match(payload.conv_id,/^[0-9a-f]{20}$/);
 assert.equal(payload.source_url,'https://claude.ai/chat/super-secret-id');
 assert.equal(payload.source_url.includes('?'),false);
});

test('two different ai conversations get two different conv_id values',async()=>{
 const x=await setup({pairingToken:'old',privacyConsent:true,privacyConsentVersion:3});
 const first=JSON.stringify({active:true,url:'https://claude.ai/chat/id-one',title:'Conversa um'});
 const second=JSON.stringify({active:true,url:'https://claude.ai/chat/id-two',title:'Conversa dois'});
 await x.run(`publish(${first})`);
 await x.run(`publish(${second})`);
 const [payloadOne,payloadTwo]=x.requests.map(request=>JSON.parse(request.options.body));
 assert.notEqual(payloadOne.conv_id,payloadTwo.conv_id);
});

test('non-ai urls never get a conv_id',async()=>{
 const x=await setup({pairingToken:'old',privacyConsent:true,privacyConsentVersion:3});
 await x.run(`publish(${tab})`);
 const payload=JSON.parse(x.requests[0].options.body);
 assert.equal(payload.conv_id,undefined);
});
test('network failure retains event',async()=>{const x=await setup({pairingToken:'old',privacyConsent:true,privacyConsentVersion:3},true);await x.run(`publish(${tab})`);assert.equal(x.state.pendingEvents.length,1)});

test('same-account pairing stores local token without exposing account token',async()=>{const x=await setup();const result=await x.run('pairWithAccount("jwt-fixture",true)');assert.equal(result.ok,true);assert.equal(x.state.pairingToken,'issued-locally');assert.equal(x.state.privacyConsent,true);assert.equal(x.state.access_token,undefined);assert.equal(x.requests[0].options.headers.Authorization,'Bearer jwt-fixture')});

test('background refreshes the shared login and renews agent access without another password',async()=>{
 const key='sb-SEU-PROJETO-auth-token';
 const x=await setup({privacyConsent:true,privacyConsentVersion:3},false,{access_token:'renewed-access',refresh_token:'renewed-refresh',expires_in:3600});
 x.state[key]=JSON.stringify({access_token:'old-access',refresh_token:'old-refresh',expires_at:Math.floor(Date.now()/1000)+30});
 await x.run('refreshAgentAuthorization(true)');
 const saved=JSON.parse(x.state[key]);
 assert.equal(saved.access_token,'renewed-access');
 assert.equal(saved.refresh_token,'renewed-refresh');
 assert.equal(x.requests.some(request=>request.url.includes('/auth/v1/token')),true);
 assert.equal(x.requests.some(request=>request.url.endsWith('/v1/pair')&&request.options.headers.Authorization==='Bearer renewed-access'),true);
 assert.equal(x.state.pairingToken,'issued-locally');
});

test('gap review reads only through the paired local agent',async()=>{
 const x=await setup({pairingToken:'local-secret',privacyConsent:true,privacyConsentVersion:3});
 const result=await x.run('fetchCollectionGaps("2026-10-02")');
 assert.equal(result.collection_state,'incomplete');
 assert.equal(result.gaps[0].id,'gap-1');
 assert.equal(x.requests[0].url.endsWith('/v1/collection-gaps'),true);
 assert.equal(x.requests[0].options.headers['X-Hour-Counter-Token'],'local-secret');
 assert.equal(JSON.parse(x.requests[0].options.body).day,'2026-10-02');
 const unpaired=await setup({privacyConsent:false});
 const unavailable=await unpaired.run('fetchCollectionGaps("2026-10-02")');
 assert.equal(unavailable.collection_state,'unavailable');
 assert.equal(unpaired.requests.length,0);
});

test('status check pairs an installed agent automatically from the saved login',async()=>{
 const key='sb-SEU-PROJETO-auth-token';
 const x=await setup({privacyConsent:true,privacyConsentVersion:3});
 x.state[key]=JSON.stringify({access_token:'saved-access',expires_at:Math.floor(Date.now()/1000)+3600});
 await x.run('lastAuthorizationAt=0');
 const result=await x.run('ensureConnection()');
 assert.equal(result.ok,true);
 assert.equal(x.state.pairingToken,'issued-locally');
 assert.equal(x.requests.some(request=>request.url.endsWith('/v1/pair')),true);
});

test('temporary agent outage preserves consent for an automatic retry',async()=>{
 const x=await setup({},true);
 const result=await x.run('pairWithAccount("saved-access",true)');
 assert.equal(result.ok,false);
 assert.equal(result.privacyConsent,true);
 assert.equal(x.state.privacyConsent,true);
});

// Task 5: pairWithAccount reads the structured 'reason' field the local
// agent now returns on 403 (expired_token vs account_mismatch) instead of
// a single generic 'different account' message for every 403.
test('pairing reports expired_token reason distinctly from account_mismatch',async()=>{
 const expired=await setup({},false,null,{ok:false,status:403,body:{ok:false,reason:'expired_token'}});
 const expiredResult=await expired.run('pairWithAccount("jwt-fixture",true)');
 assert.equal(expiredResult.ok,false);
 assert.equal(expiredResult.state,'sessionExpired');

 const mismatch=await setup({},false,null,{ok:false,status:403,body:{ok:false,reason:'account_mismatch'}});
 const mismatchResult=await mismatch.run('pairWithAccount("jwt-fixture",true)');
 assert.equal(mismatchResult.ok,false);
 assert.equal(mismatchResult.state,'incompatibleAccount');
 assert.notEqual(mismatchResult.error,expiredResult.error);
});

test('pairing without a structured reason falls back to a generic technical error state',async()=>{
 const x=await setup({},false,null,{ok:false,status:500,body:{ok:false}});
 const result=await x.run('pairWithAccount("jwt-fixture",true)');
 assert.equal(result.ok,false);
 assert.equal(result.state,'technicalError');
});

// Task 5: verifyConnection must report a 'state' field in every branch so
// the frontend can render a specific status instead of inferring one from
// 'ok' and 'error' text alone.
test('verifyConnection reports needsConsent state without privacy consent',async()=>{
 const x=await setup({pairingToken:'old'});
 const result=await x.run('verifyConnection()');
 assert.equal(result.ok,false);
 assert.equal(result.state,'needsConsent');
});

test('verifyConnection reports pairing state when no pairing token exists yet',async()=>{
 const x=await setup({privacyConsent:true,privacyConsentVersion:3});
 const result=await x.run('verifyConnection()');
 assert.equal(result.ok,false);
 assert.equal(result.state,'pairing');
});

test('verifyConnection reports connected state on a successful ping',async()=>{
 const x=await setup({pairingToken:'local-secret',privacyConsent:true,privacyConsentVersion:3});
 const result=await x.run('verifyConnection()');
 assert.equal(result.ok,true);
 assert.equal(result.state,'connected');
});

test('verifyConnection reports agentUnavailable state when the local agent does not respond',async()=>{
 const x=await setup({pairingToken:'local-secret',privacyConsent:true,privacyConsentVersion:3},true);
 const result=await x.run('verifyConnection()');
 assert.equal(result.ok,false);
 assert.equal(result.state,'agentUnavailable');
});

// Task 5: a manual reconnect must bypass the auto-retry interval. The
// message listener reads message.force and forwards it into
// refreshAgentAuthorization so a click right after an automatic failure
// still attempts immediately instead of silently no-op'ing.
test('verify-connection message with force bypasses the auto-retry interval',async()=>{
 const key='sb-SEU-PROJETO-auth-token';
 const x=await setup({privacyConsent:true,privacyConsentVersion:3});
 x.state[key]=JSON.stringify({access_token:'saved-access',expires_at:Math.floor(Date.now()/1000)+3600});
 // Simulate an automatic attempt that just failed, within the 30s retry window
 await x.run('lastAuthorizationAt=Date.now();lastAuthorizationSucceeded=false');
 let responded=null;
 await x.run(`new Promise(resolve=>{chrome.runtime.onMessage.addListener=()=>{};ensureConnection(true).then(r=>{responded=r;resolve()})})`);
 assert.equal(x.requests.some(request=>request.url.endsWith('/v1/pair')),true,'force should trigger a pairing attempt despite recent failure');
});

test('activating a scope with a client id sends it to the local agent',async()=>{
 const x=await setup({pairingToken:'local-secret',privacyConsent:true,privacyConsentVersion:3});
 await x.run('activateScope("proj-a","doc-1",1,"cli-x")');
 const body=JSON.parse(x.requests[0].options.body);
 assert.equal(x.requests[0].url.endsWith('/v1/project-scope/activate'),true);
 assert.equal(body.project_id,'proj-a');
 assert.equal(body.client_id,'cli-x');
});

test('activating a scope without a client id sends it as null',async()=>{
 const x=await setup({pairingToken:'local-secret',privacyConsent:true,privacyConsentVersion:3});
 await x.run('activateScope("proj-a","doc-1",1)');
 const body=JSON.parse(x.requests[0].options.body);
 assert.equal(body.client_id,null);
});

test('project-scope-activate message forwards clientId to the agent',async()=>{
 const x=await setup({pairingToken:'local-secret',privacyConsent:true,privacyConsentVersion:3});
 await x.run(`new Promise(resolve=>{onMessageExternalHandler({type:'project-scope-activate',projectId:'proj-a',documentId:'doc-1',clientId:'cli-x'},{origin:'https://app.exemplo.com.br',tab:{id:1}},resolve)})`);
 const body=JSON.parse(x.requests[0].options.body);
 assert.equal(body.client_id,'cli-x');
});

test('aceite anterior (sem o número do chat) não autoriza e não é renovado sozinho',async()=>{
 const key='sb-SEU-PROJETO-auth-token';
 const x=await setup({pairingToken:'old',privacyConsent:true,privacyConsentVersion:2,pendingEvents:[{event_id:'keep'}],[key]:JSON.stringify({access_token:'a',refresh_token:'r',expires_at:9999999999})});
 await x.run(`publish(${tab})`);await x.run('refreshAgentAuthorization(true)');
 assert.equal(x.requests.length,0);assert.equal(x.state.privacyConsentVersion,2);assert.equal(x.state.pendingEvents.length,1);
 assert.equal((await x.run('verifyConnection()')).state,'needsConsent');
});
test('Komunic guarda só o número do chat',async()=>{
 const x=await setup({pairingToken:'old',privacyConsent:true,privacyConsentVersion:3});
 const casos=[
  ['https://app.komunic.net/newchat?chat=94','https://app.komunic.net/newchat/chat/94'],
  ['https://app.komunic.net/newchat?nome=Ana&chat=94&fone=34999#x','https://app.komunic.net/newchat/chat/94'],
  ['https://app.komunic.net/newchat/?chat=94','https://app.komunic.net/newchat/chat/94'],
  ['https://app.komunic.net/newchat?chat=Ana','https://app.komunic.net/newchat'],
  ['https://app.komunic.net/newchat?chat=1234567890123','https://app.komunic.net/newchat'],
  ['https://app.komunic.net/newchat','https://app.komunic.net/newchat'],
  ['https://app.komunic.net/contacts?chat=94','https://app.komunic.net/contacts'],
  ['https://app.komunic.net.golpe.com/newchat?chat=94','https://app.komunic.net.golpe.com/newchat'],
  ['http://app.komunic.net/newchat?chat=94','http://app.komunic.net/newchat'],
  ['https://app.komunic.net:8443/newchat?chat=94','https://app.komunic.net:8443/newchat'],
 ];
 for(const [url,esperado] of casos){
  x.requests.length=0;await x.run(`publish(${JSON.stringify({active:true,url,title:'Komunic'})})`);
  const corpo=x.requests[0].options.body;
  assert.equal(JSON.parse(corpo).source_url,esperado,url);
  assert.equal(/34999|nome=/.test(corpo),false);
 }
});
