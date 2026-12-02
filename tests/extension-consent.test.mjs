import {test} from 'node:test';
import assert from 'node:assert/strict';
const state={},previous=new Map();
globalThis.localStorage={getItem:key=>previous.get(key)||null,setItem:(key,value)=>previous.set(key,value),removeItem:key=>previous.delete(key)};
globalThis.chrome={runtime:{id:'fixture',getManifest:()=>({version:'0.6.8'})},storage:{local:{get:async keys=>Object.fromEntries((Array.isArray(keys)?keys:[keys]).map(k=>[k,state[k]])),set:async values=>Object.assign(state,values),remove:async key=>{delete state[key]}}}};
const api=await import('../src/extension.ts');
function reset(values={}){for(const key of Object.keys(state))delete state[key];Object.assign(state,values)}
test('existing pairing can consent without entering another token',async()=>{reset({pairingToken:'existing',pendingEvents:[1]});await api.savePairingToken('',true);assert.equal(state.pairingToken,'existing');assert.equal(state.privacyConsent,true);assert.equal(state.privacyConsentVersion,3);assert.deepEqual(state.pendingEvents,[1]);assert.ok(state.privacyConsentAt)});
test('consent false never mutates pairing',async()=>{reset({pairingToken:'existing'});await assert.rejects(()=>api.savePairingToken('replacement',false));assert.deepEqual(state,{pairingToken:'existing'})});
test('first pairing requires a token',async()=>{reset();await assert.rejects(()=>api.savePairingToken('',true));assert.deepEqual(state,{})});
test('new token replaces only pairing fields',async()=>{reset({pendingEvents:[1],lastSyncAt:'keep'});await api.savePairingToken(' new ',true);assert.equal(state.pairingToken,'new');assert.deepEqual(state.pendingEvents,[1]);assert.equal(state.lastSyncAt,'keep')});
test('pairing state exposes flags only',async()=>{reset({pairingToken:'secret',privacyConsent:true,privacyConsentVersion:3});assert.deepEqual(await api.getPairingState(),{paired:true,privacyConsent:true})});

test('account pairing passes the session transiently to extension worker',async()=>{reset();let seen;chrome.runtime.sendMessage=async message=>{seen=message;return {ok:true,pending:0}};const result=await api.pairWithAccount('jwt-test',true);assert.equal(result.ok,true);assert.deepEqual(seen,{type:'pair-with-account',accessToken:'jwt-test',privacyConsent:true});assert.deepEqual(state,{})});

test('auth session migrates to shared extension storage and signs out cleanly',async()=>{
 reset();
 previous.set('auth-key','prior-session');
 assert.equal(await api.extensionAuthStorage.getItem('auth-key'),'prior-session');
 assert.equal(state['auth-key'],'prior-session');
 assert.equal(previous.has('auth-key'),false);
 await api.extensionAuthStorage.setItem('auth-key','new-session');
 assert.equal(state['auth-key'],'new-session');
 await api.extensionAuthStorage.removeItem('auth-key');
 assert.equal(state['auth-key'],undefined);
 assert.equal(await api.extensionAuthStorage.getItem('auth-key'),null);
});

test('sign-out disables browser capture without deleting pending events',async()=>{
 reset({pairingToken:'paired',privacyConsent:true,pendingEvents:[{event_id:'keep'}]});
 await api.clearPairingAfterSignOut();
 assert.equal(state.pairingToken,'');
 assert.equal(state.privacyConsent,false);
 assert.equal(state.pendingEvents[0].event_id,'keep');
});
test('gap status is requested through extension worker',async()=>{
 reset({pairingToken:'secret',privacyConsent:true});
 let seen;chrome.runtime.sendMessage=async message=>{seen=message;return {collection_state:'incomplete',gaps:[]}};
 const result=await api.getCollectionGaps('2026-10-02');
 assert.equal(result.collection_state,'incomplete');
 assert.deepEqual(seen,{type:'collection-gaps',day:'2026-10-02'});
});

test('legacy consent does not authorize path-level capture',async()=>{
 reset({pairingToken:'secret',privacyConsent:true,privacyConsentVersion:1});
 assert.deepEqual(await api.getPairingState(),{paired:true,privacyConsent:false});
});
test('aceite sem o número do chat do Komunic pede novo aceite',async()=>{
 reset({pairingToken:'secret',privacyConsent:true,privacyConsentVersion:2});
 assert.deepEqual(await api.getPairingState(),{paired:true,privacyConsent:false});
});
