/**
 * Captura cada rota nos quatro temas, para revisão visual.
 *
 *   npm run dev &
 *   SHOT_OUT=docs/design/shots-antes node scripts/shot-themes.mjs
 *
 * Observações sobre este app, descobertas ao escrever o script:
 *  - `networkidle` nunca chega: o painel faz polling de conexão contínuo.
 *    Espera-se por um seletor concreto.
 *  - O modal de conexão abre sozinho e intercepta cliques e capturas; é
 *    fechado com Escape antes de fotografar.
 *  - As rotas do painel exigem sessão. Sem login elas caem no fluxo de
 *    autenticação; a captura registra o que aparece de fato, e o relatório
 *    diz quais rotas não puderam ser cobertas autenticadas.
 */
import {chromium} from 'playwright';
import {mkdir} from 'node:fs/promises';

const BASE = process.env.SHOT_BASE ?? 'http://localhost:5173';
const OUT = process.env.SHOT_OUT ?? 'docs/design/shots';
const THEMES = ['blue', 'red', 'white', 'black'];

// Rotas reais, conferidas em src/GridApp.tsx (dashboardRoutes + landing).
const ROUTES = [
  ['publica', '/'],
  ['minha-conta', '/minha-conta'],
  ['registros', '/registros'],
  ['historico', '/historico'],
  ['extensao', '/extensao'],
  ['ajuda', '/ajuda'],
  ['projetos', '/projetos'],
  ['relatorios', '/relatorios'],
  ['metas', '/metas'],
  ['administracao', '/administracao'],
];

const VIEWPORTS = [['desktop', 1440, 900], ['estreito', 390, 844]];

await mkdir(OUT, {recursive: true});
const browser = await chromium.launch();
let shots = 0;

for (const [vpName, width, height] of VIEWPORTS) {
  for (const theme of THEMES) {
    // Contexto novo por tema: addInitScript acumula, e reusar o contexto
    // faria o último script sobrescrever os anteriores.
    const context = await browser.newContext({viewport: {width, height}});
    await context.addInitScript(t => {
      try { localStorage.setItem('hour-counter-color-theme-v1', t); } catch {}
    }, theme);
    const page = await context.newPage();

    for (const [name, route] of ROUTES) {
      await page.goto(BASE + route, {waitUntil: 'domcontentloaded'});
      await page.waitForSelector('.grid-app, .hc-dashboard', {timeout: 20000});
      for (let i = 0; i < 3; i++) {
        if (!await page.locator('dialog[open]').count()) break;
        await page.keyboard.press('Escape');
        await page.waitForTimeout(250);
      }
      // As seções usam [data-reveal] + IntersectionObserver. Numa captura
      // fullPage a viewport não rola, então sem isto tudo abaixo da dobra sai
      // em branco — e parece perda de conteúdo quando não é.
      await page.evaluate(async () => {
        const step = window.innerHeight * 0.8;
        for (let y = 0; y < document.body.scrollHeight; y += step) {
          window.scrollTo(0, y);
          await new Promise(r => setTimeout(r, 90));
        }
        window.scrollTo(0, 0);
        await new Promise(r => setTimeout(r, 200));
      });
      await page.waitForTimeout(500);

      const actual = await page.evaluate(() => document.documentElement.dataset.hcTheme);
      // Sem esta asserção uma captura silenciosamente azul passaria por vermelha.
      if (actual && actual !== theme) {
        throw new Error(`${route} @ ${vpName}: esperado ${theme}, obtido ${actual}`);
      }
      await page.screenshot({path: `${OUT}/${vpName}-${theme}-${name}.png`, fullPage: true});
      shots++;
    }
    await context.close();
  }
}

await browser.close();
console.log(`${shots} capturas em ${OUT}`);
