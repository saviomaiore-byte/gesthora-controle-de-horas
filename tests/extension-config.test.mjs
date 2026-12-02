import {test} from 'node:test';
import assert from 'node:assert/strict';
import {validateExtensionConfig} from '../scripts/extension-config.mjs';
const url='https://SEU-PROJETO.supabase.co';
const valid={supabaseUrl:url,collectorSource:`SUPABASE = '${url}'`,manifest:{version:'0.6.8',host_permissions:['https://yvjsksmaovlgnxbtcnov.supabase.co/*']}};
test('validates primary destination and replaces stale permissions',()=>{const r=validateExtensionConfig(valid);assert.equal(r.origin,url);assert.deepEqual(r.hostPermissions,['http://127.0.0.1:5601/*',url+'/*']);assert.equal(valid.manifest.version,'0.6.8')});
for(const [name,override] of [['missing',{supabaseUrl:undefined}],['old bank',{supabaseUrl:'https://yvjsksmaovlgnxbtcnov.supabase.co'}],['collector mismatch',{collectorSource:"SUPABASE = 'https://example.com'"}],['malformed',{supabaseUrl:'not-url'}]])test(name+' config rejected',()=>assert.throws(()=>validateExtensionConfig({...valid,...override})));
