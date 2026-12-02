import {test} from 'node:test';
import assert from 'node:assert/strict';
import {createWebAgentClient} from '../src/webAgent.ts';

function fixture({status=200,failRpc=false,identity='user'}={}) {
  const calls=[],values=new Map();
  const storage={getItem:key=>values.get(key)||null,setItem:(key,value)=>values.set(key,value),removeItem:key=>values.delete(key)};
  const client=createWebAgentClient({storage,request:async function(url,options){
    assert.equal(this,undefined,'native fetch must not receive the dependency object as its receiver');
    calls.push(url);
    const data=url.endsWith('/prepare')?{protocol:2,attempt_id:'attempt',device_id:'device',secret_hash:'hash'}:
      {protocol:2,ok:true,state:'active',device_id:'device',credential_id:'credential',user_id:identity};
    return new Response(JSON.stringify(data),{status});
  },rpc:async(name)=>{calls.push(name);return {data:{ok:true,credential_id:'credential'},error:failRpc?{message:'failed'}:null}}});
  client.setSession({access_token:'access',user:{id:'user'}});
  return {client,calls,values};
}

test('no local requests until explicit consent and action',async()=>{
  const {client,calls}=fixture();
  assert.equal((await client.check()).state,'needsConsent');
  assert.equal((await client.connect(false)).state,'needsConsent');
  assert.equal(calls.length,0);
});

test('web review reads and assigns passive overlap only with existing consent',async()=>{
 const requests=[];
 const values=new Map([['hour-counter:native-consent:user','native-v1']]);
 const client=createWebAgentClient({
  storage:{getItem:key=>values.get(key)||null,setItem:(key,value)=>values.set(key,value),removeItem:key=>values.delete(key)},
  request:async(url,options)=>{
   requests.push({url,options});
   return new Response(JSON.stringify({protocol:2,ok:true,periods:[{id:7}]}));
  },rpc:async()=>({data:null,error:null})
 });
 client.setSession({access_token:'user-token',user:{id:'user'}});
 assert.equal((await client.passiveOverlaps('2026-10-28'))[0].id,7);
 assert.equal(await client.choosePassiveOverlap('2026-10-28',7,'media'),true);
 assert.equal(requests.length,2);
 assert.equal(requests[1].options.headers.Authorization,'Bearer user-token');
 assert.equal(JSON.parse(requests[1].options.body).choice,'media');
});

test('an active reply without matching identity cannot report connected',async()=>{
  for(const identity of ['', 'other']) {
    const {client,values}=fixture({identity});
    assert.equal((await client.connect(true)).ok,false);
    assert.equal(values.size,0);
  }
});
test('connects by registering only the hash and verifies local activation',async()=>{
  const {client,calls,values}=fixture();
  const result=await client.connect(true);
  assert.equal(result.ok,true);assert.equal(result.nativeConsent,true);
  assert.equal(result.privacyConsent,undefined);
  assert.deepEqual(calls.map(x=>x.split('/').at(-1)),['prepare','authorize_capture_device','activate','status']);
  assert.equal([...values.values()].includes('access'),false);
});
test('failed server authorization never activates the local attempt',async()=>{
  const {client,calls}=fixture({failRpc:true});
  assert.equal((await client.connect(true)).ok,false);
  assert.equal(calls.some(x=>x.endsWith('/activate')),false);
});
test('old agent produces an update instruction, not connected',async()=>{
  const {client}=fixture({status:404});
  const result=await client.connect(true);
  assert.equal(result.ok,false);assert.match(result.error,/Atualize/);
});
test('logout clears web access but does not revoke the device',async()=>{
  const {client,calls}=fixture();await client.connect(true);
  client.setSession(null);
  assert.equal((await client.check()).state,'sessionExpired');
  assert.equal(calls.includes('revoke_capture_device'),false);
});
test('explicit revocation clears consent and stops local polling',async()=>{
  const {client,calls}=fixture();await client.connect(true);
  await client.revoke('credential');const length=calls.length;
  assert.equal((await client.check()).state,'needsConsent');assert.equal(calls.length,length);
});

test('changing account while prepare is in flight discards its result',async()=>{
  let finish;const calls=[];
  const pending=new Promise(resolve=>{finish=resolve});
  const client=createWebAgentClient({storage:{getItem:()=>null,setItem:()=>assert.fail('stale consent'),removeItem:()=>{}},
    request:()=>pending,rpc:async name=>{calls.push(name);return {data:{ok:true},error:null}}});
  client.setSession({access_token:'a',user:{id:'user-a'}});
  const connecting=client.connect(true);
  client.setSession({access_token:'b',user:{id:'user-b'}});
  finish(new Response(JSON.stringify({protocol:2,attempt_id:'attempt',device_id:'device',secret_hash:'hash'})));
  assert.equal((await connecting).state,'sessionExpired');
  assert.deepEqual(calls,[]);
  assert.equal((await client.check()).state,'needsConsent');
});

test('revocation invalidates a delayed active status response',async()=>{
  let finish,calls=0;const values=new Map([['hour-counter:native-consent:user','native-v1']]);
  const pending=new Promise(resolve=>{finish=resolve});
  const client=createWebAgentClient({storage:{getItem:key=>values.get(key),setItem:(key,value)=>values.set(key,value),removeItem:key=>values.delete(key)},
    request:async()=>++calls===1?pending:new Response(JSON.stringify({protocol:2,ok:false,state:'revoked',user_id:'user'})),
    rpc:async()=>({data:{ok:true},error:null})});
  client.setSession({access_token:'a',user:{id:'user'}});
  const checking=client.check();
  await client.revoke('credential');
  finish(new Response(JSON.stringify({protocol:2,ok:true,state:'active',user_id:'user',device_id:'device',credential_id:'credential'})));
  assert.equal((await checking).ok,false,'old status must not resurrect connection');
  assert.equal((await client.check()).state,'needsConsent');
});
