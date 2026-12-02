import {chromium} from 'playwright';
import assert from 'node:assert/strict';
import {spawn} from 'node:child_process';
import {mkdirSync} from 'node:fs';
const server=spawn(process.execPath,['node_modules/vite/bin/vite.js','preview','--host','127.0.0.1','--port','5181','--strictPort'],{windowsHide:true,stdio:'ignore'});
let browser;
try{
 for(let i=0;i<60;i++){try{if((await fetch('http://127.0.0.1:5181')).ok)break;}catch{}await new Promise(r=>setTimeout(r,500));}
 browser=await chromium.launch({headless:true});
 const user='fe4dcaca-4c8e-4371-a4aa-62a4fab11d2a';
 const day=new Date().toLocaleDateString('en-CA',{timeZone:'America/Sao_Paulo'});
 const entry=(id,start,hours)=>({id,data:day,descricao:'Aplicativo simulado '+id,detalhe:null,horas_gastas:hours,
  tipo:'interno',modo:'manual',status:'finalizado',approval_status:'aprovado',hora_inicio:`${day}T${start}:00-03:00`,
  hora_fim:`${day}T17:00:00-03:00`,capture_bucket_id:id,timer_session_id:null,projeto_id:null,cliente_id:null,empresa_id:null,
  projetos:null,clientes:null,empresas:null});
 for(const width of [1365,390]){
  const context=await browser.newContext({viewport:{width,height:950},timezoneId:'America/Sao_Paulo'});
  await context.addInitScript(({user})=>localStorage.setItem('sb-SEU-PROJETO-auth-token',JSON.stringify({
   access_token:'test-token',refresh_token:'test-refresh',token_type:'bearer',expires_at:4102444800,
   user:{id:user,email:'simulado@example.invalid',role:'authenticated',aud:'authenticated'}})),{user});
  await context.route('https://**/rest/v1/**',route=>{
   const url=new URL(route.request().url());let data=[];
   if(url.pathname.endsWith('/profiles'))data={id:user,active:true,role:'employee',full_name:'Validação simulada'};
   else if(url.pathname.endsWith('/apontamentos'))data=url.searchParams.get('status')==='eq.em_andamento'?null:[entry('a','07:20',1),entry('b','07:34',0.5)];
   return route.fulfill({status:200,contentType:'application/json',body:JSON.stringify(data)});
  });
  const page=await context.newPage(),errors=[];page.on('pageerror',e=>errors.push(e.message));
  await page.goto('http://127.0.0.1:5181/registros',{waitUntil:'networkidle'});
  await page.keyboard.press('Escape');
  await page.locator('.rg-item .rg-time').first().waitFor();
  const times=await page.locator('.rg-item .rg-time').allTextContents();
  assert(times.includes('07:20 – 08:20'),JSON.stringify(times));
  assert(times.includes('08:20 – 08:50'),JSON.stringify(times));
  assert.deepEqual(errors,[]);
  mkdirSync('output',{recursive:true});
  await page.screenshot({path:`output/records-packed-hours-${width}.png`,fullPage:true});
  console.log('PASS rendered records sequential hours',width,times);
  await context.close();
 }
}finally{await browser?.close();server.kill();}
