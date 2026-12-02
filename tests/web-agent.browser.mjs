import assert from 'node:assert/strict';
import {chromium} from 'playwright';
import {mkdirSync} from 'node:fs';
import {spawn} from 'node:child_process';
const vite=process.env.TEST_BASE_URL?null:spawn(process.execPath,['../../node_modules/vite/bin/vite.js','preview','--host','127.0.0.1','--port','5179','--strictPort'],{windowsHide:true,stdio:'ignore'});
const base=process.env.TEST_BASE_URL||'http://127.0.0.1:5179';
const output='.superpowers/sdd/2026-10-08-agente-sem-extensao';
mkdirSync(output,{recursive:true});
const userId='fe4dcaca-4c8e-4371-a4aa-62a4fab11d2a';
const browser=await chromium.launch({headless:true});
try {
 for(let i=0;i<60;i++){
  try{if((await fetch(base)).ok)break;}catch{}
  if(i===59)throw Error('Local Vite did not start');
  await new Promise(resolve=>setTimeout(resolve,500));
 }
 for(const width of [1365,390]){
  const context=await browser.newContext({viewport:{width,height:width===390?844:900}});
  await context.addInitScript(({userId})=>{
   localStorage.setItem('sb-SEU-PROJETO-auth-token',JSON.stringify({
    access_token:'test-token',refresh_token:'test-refresh',token_type:'bearer',expires_in:31536000,expires_at:4102444800,
    user:{id:userId,email:'teste@example.invalid',role:'authenticated',aud:'authenticated'}
   }));
  },{userId});
  let active=false,revoked=false,localCalls=0;
  const json=(route,data,status=200)=>route.fulfill({status,contentType:'application/json',body:JSON.stringify(data)});
  await context.route('https://**/rest/v1/**',route=>{
   const path=new URL(route.request().url()).pathname;
   if(path.endsWith('/profiles'))return json(route,{id:userId,full_name:'Teste local (simulado)',active:true,role:'employee'});
   if(path.endsWith('/authorize_capture_device'))return json(route,{ok:true,credential_id:'credential'});
   if(path.endsWith('/revoke_capture_device')){revoked=true;return json(route,{ok:true});}
   return json(route,[]);
  });
  await context.route('http://127.0.0.1:5601/**',route=>{
   localCalls++;
   const path=new URL(route.request().url()).pathname;
   if(path.endsWith('/prepare'))return json(route,{protocol:2,attempt_id:'attempt',device_id:'device',secret_hash:'hash'});
   if(path.endsWith('/activate'))active=true;
   return json(route,{protocol:2,ok:active&&!revoked,state:revoked?'revoked':active?'active':'unpaired',
    credential_id:'credential',device_id:'device',user_id:userId});
  });
  const page=await context.newPage(),errors=[];
  page.on('pageerror',error=>errors.push(error.message));
  page.on('requestfailed',request=>console.log('REQUEST FAILED',request.url(),request.failure()?.errorText));
  page.on('response',response=>{if(response.status()>=400)console.log('HTTP',response.status(),response.url());});
  await page.goto(base+'/#/',{waitUntil:'domcontentloaded'});
  const checkbox=page.getByRole('checkbox');
  try{await checkbox.waitFor({timeout:30000});}catch(error){
   console.log('DOM',await page.locator('body').innerText(),'ERRORS',errors);
   await page.screenshot({path:output+'/web-failure-'+width+'.png',fullPage:true});
   throw error;
  }
  assert.equal(await checkbox.isEnabled(),true);
  assert.equal(localCalls,0,'no local contact before explicit consent');
  assert.equal(await page.getByText('Abra esta página pela extensão instalada para conectar o navegador.').count(),0);
  await page.screenshot({path:output+'/web-consent-'+width+'.png',fullPage:true});
  await checkbox.check();
  await page.getByRole('button',{name:'Conectar este computador',exact:true}).click();
  try{await page.waitForFunction(()=>!document.querySelector('dialog')?.open);}catch(error){
   console.log('AFTER CONNECT', {active,localCalls,errors},await page.locator('body').innerText());
   await page.screenshot({path:output+'/web-connect-failure-'+width+'.png',fullPage:true});
   throw error;
  }
  assert.equal(active,true);
  await page.getByRole('button',{name:'Minha conta',exact:true}).click();
  await page.getByRole('button',{name:'Desvincular este computador',exact:true}).waitFor();
  await page.screenshot({path:output+'/web-connected-'+width+'.png',fullPage:true});
  assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),true,'no page horizontal overflow');
  await page.getByRole('button',{name:'Desvincular este computador',exact:true}).click();
  assert.equal(revoked,false,'confirmation required');
  await page.getByRole('button',{name:'Confirmar desvinculação',exact:true}).click();
  await checkbox.waitFor();
  assert.equal(revoked,true);
  assert.deepEqual(errors,[]);
  await context.close();
  console.log('PASS simulated web consent/connect/revoke, viewport '+width);
 }
} finally {await browser.close();vite?.kill();}
