import assert from 'node:assert/strict';
import { chromium } from 'playwright';

const browser = await chromium.launch({headless: true});
try {
  const context = await browser.newContext();
  const userId = 'fe4dcaca-4c8e-4371-a4aa-62a4fab11d2a';
  await context.addInitScript(({userId}) => {
    const key = 'sb-SEU-PROJETO-auth-token';
    const session = {
      access_token: 'test-token',
      refresh_token: 'test-refresh',
      token_type: 'bearer',
      expires_in: 31536000,
      expires_at: 4102444800,
      user: {id: userId, email: 'teste@example.invalid', role: 'authenticated', aud: 'authenticated'}
    };
    const data = {[key]: JSON.stringify(session)};
    Object.defineProperty(window, 'chrome', {configurable: true, value: {
      runtime: {id: 'test-hour-counter', getManifest: () => ({version: '0.6.12'}), sendMessage: async () => ({ok:false,state:'agentUnavailable',pending:0})},
      storage: {local: {
        get: async keyOrKeys => Object.fromEntries((Array.isArray(keyOrKeys) ? keyOrKeys : [keyOrKeys]).map(key => [key,data[key]])),
        set: async values => Object.assign(data, values),
        remove: async key => {delete data[key]}
      }}
    }});
  }, {userId});
  await context.route('**/rest/v1/profiles*', route => route.fulfill({
    status: 200,
    headers: {'content-type':'application/json'},
    body: JSON.stringify({id:userId,full_name:'Teste Local',active:true,role:'employee'})
  }));
  const page = await context.newPage();
  const errors = [];
  page.on('pageerror', error => errors.push(error.message));
  await page.goto('http://127.0.0.1:5179/#/', {waitUntil:'domcontentloaded'});
  await page.getByRole('button', {name:'Autorizar conexão'}).waitFor({timeout:15000});
  if (await page.locator('dialog.grid-dialog').evaluate(node => node.open).catch(() => false)) await page.getByRole('button', {name:'Fechar conexão'}).click();
  await page.getByRole('button', {name:'Autorizar conexão'}).click();
  const openAfterAuthorize = await page.locator('dialog.grid-dialog').evaluate(node => node.open).catch(() => false);
  if (openAfterAuthorize) await page.getByRole('button', {name:'Fechar conexão'}).click();
  await page.getByRole('button', {name:'Configurar conexão'}).waitFor({timeout:15000});
  await page.getByRole('button', {name:'Configurar conexão'}).click();
  const openAfterConfigure = await page.locator('dialog.grid-dialog').evaluate(node => node.open).catch(() => false);
  await page.goto('http://127.0.0.1:5179/#/extensao', {waitUntil:'domcontentloaded'});
  await page.getByRole('button', {name:'Gerenciar conexão'}).waitFor({timeout:15000});
  if (await page.locator('dialog.grid-dialog').evaluate(node => node.open).catch(() => false)) await page.getByRole('button', {name:'Fechar conexão'}).click();
  await page.getByRole('button', {name:'Gerenciar conexão'}).click();
  const openAfterManage = await page.locator('dialog.grid-dialog').evaluate(node => node.open).catch(() => false);
  console.log(JSON.stringify({openAfterAuthorize,openAfterConfigure,openAfterManage,errors}));
  assert.equal(openAfterAuthorize, true, 'Autorizar conexão deve abrir o diálogo');
  assert.equal(openAfterConfigure, true, 'Configurar conexão deve abrir o diálogo');
  assert.equal(openAfterManage, true, 'Gerenciar conexão deve abrir o diálogo');
} finally {
  await browser.close();
}
