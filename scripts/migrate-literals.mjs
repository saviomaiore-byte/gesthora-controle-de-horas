/**
 * Converte os literais de cor dos três CSS em tokens --hc-*.
 *
 *   node scripts/migrate-literals.mjs --dry    (relatório, não grava)
 *   node scripts/migrate-literals.mjs          (aplica)
 *
 * Regras:
 *  - Hex opaco  -> var(--hc-TOKEN) do agrupamento daquela cor.
 *  - Hex com alfa -> color-mix(in srgb, var(--hc-TOKEN) P%, transparent),
 *    com P = alfa/255. A conversão é exata: #09bcbc55 == accent a 33,33%.
 *  - Cor não mapeada aborta o script. Nada de conversão parcial silenciosa.
 *
 * Não roda sobre a camada 1 (os blocos html[data-hc-theme]), que é onde os
 * hexes devem continuar existindo.
 */
import {readFileSync, writeFileSync} from 'node:fs';

const DRY = process.argv.includes('--dry');

// cor-base (6 dígitos, minúscula) -> token. Derivado do agrupamento a ≤5/canal
// documentado no plano; a cauda longa de cianos colapsa por semântica.
const MAP = {
  // Superfícies
  '000000': 'bg-void',
  '020406': 'bg-page', '020609': 'bg-page', '03070b': 'bg-page',
  '080d11': 'bg-panel', '040b0e': 'bg-panel', '04090d': 'bg-panel',
  '041014': 'bg-panel', '03080c': 'bg-panel', '060d12': 'bg-panel',
  '030a0d': 'bg-panel', '040b10': 'bg-panel', '03090d': 'bg-panel',
  '0a1419': 'bg-card', '0a151a': 'bg-card', '091318': 'bg-card',
  '0b1217': 'bg-card', '0b171d': 'bg-card', '071116': 'bg-card',
  '0b1519': 'bg-card', '0a161b': 'bg-card', '09171c': 'bg-card',
  '0a141b': 'bg-card', '080f14': 'bg-card', '0a1116': 'bg-card',
  '0b181d': 'bg-card',
  '0d1a20': 'bg-card-alt', '0d1b21': 'bg-card-alt',
  '102027': 'bg-raised', '112027': 'bg-raised',
  '10262b': 'bg-inset', '0b252b': 'bg-inset', '10242b': 'bg-inset',
  '0d2227': 'bg-inset', '102228': 'bg-inset',

  // Bordas
  '161c1e': 'line',
  '17282d': 'line-soft', '142a31': 'line-soft', '1b2a30': 'line-soft',
  '16343e': 'line-strong', '18343d': 'line-strong', '123943': 'line-strong',
  '163136': 'line-strong', '1d3f47': 'line-strong', '16414a': 'line-strong',
  '24535a': 'line-accent', '28525a': 'line-accent', '29575d': 'line-accent',
  '174557': 'line-accent', '28464d': 'line-accent', '294149': 'line-accent',
  '365256': 'line-bright', '2a5f62': 'line-bright', '2e6a72': 'line-bright',

  // Texto
  'e2e9ea': 'text', 'e2e7e8': 'text',
  'a9babc': 'text-soft', '9db6c0': 'text-soft', 'bdd0d6': 'text-soft',
  'bdccce': 'text-soft',
  '91a4a9': 'text-muted', '90afb3': 'text-muted', '91aab3': 'text-muted',
  '9eb2b5': 'text-muted', 'a5acad': 'text-muted', '88aab4': 'text-muted',
  '89a7b2': 'text-muted',
  '859094': 'text-dim', '89999b': 'text-dim', '86999c': 'text-dim',
  '829b9d': 'text-dim',
  '71888c': 'text-faint', '72878a': 'text-faint', '657b7f': 'text-faint',
  '607980': 'text-faint', '617a7e': 'text-faint', '5a7a82': 'text-faint',
  '557c81': 'text-faint',

  // Acento
  '07777e': 'accent-deep', '087d86': 'accent-deep',
  '09bcbc': 'accent', '16bdc3': 'accent', '00bdc2': 'accent',
  '00d4df': 'accent-bright', '00d9df': 'accent-bright', '00cbd3': 'accent-bright',
  '00cbd4': 'accent-bright', '00ced5': 'accent-bright',
  '06e1e3': 'accent-hot', '00dbe5': 'accent-hot', '25d8ed': 'accent-hot',
  '36d4d4': 'accent-hot',
  '91e0db': 'accent-pale', '9debe3': 'accent-pale', '69d9d2': 'accent-pale',
  '73bfba': 'accent-pale', '68e6e6': 'accent-pale', '72eeee': 'accent-pale',
  'd8f7ff': 'accent-wash', 'c1eee9': 'accent-wash',

  // Status
  '00e6a6': 'ok', '00e4ad': 'ok',
  '4ad6b3': 'ok-soft', '51cb8f': 'ok-soft', '6fd5af': 'ok-soft',
  '69f3ce': 'ok-soft', '73ffcb': 'ok-soft',
  '062a2c': 'ok-bg', '063e39': 'ok-bg',
  'eaba67': 'warn', 'd6b151': 'warn', 'd7b04e': 'warn',
  'f5b274': 'warn-soft', 'ffb244': 'warn-soft', 'e5c47f': 'warn-soft',
  'f16c6c': 'danger',

  // Texto sobre o acento (botao primario), nao uma superficie.
  '001315': 'on-accent',

  // Bloco de código
  '758b8f': 'code-dim',
  'e8879b': 'code-pink',
  'd4c87d': 'code-yellow',

  // Especiais: ver o relatório de contexto no plano.
  // #000X em background é scrim de modal e em box-shadow é sombra; ambos
  // precisam continuar escuros no tema branco, então NÃO usam bg-void.
  '__scrim': 'scrim',
  'ffffff': 'sheen',
};

/** #abc / #abcd / #aabbcc / #aabbccdd -> {base, alpha 0..1} */
function parse(hex) {
  let h = hex.slice(1).toLowerCase();
  if (h.length === 3 || h.length === 4) h = h.split('').map(c => c + c).join('');
  const base = h.slice(0, 6);
  const alpha = h.length === 8 ? parseInt(h.slice(6, 8), 16) / 255 : 1;
  return {base, alpha};
}

/** Preto puro com alfa: scrim (background) ou sombra. Nunca bg-void. */
const isInk = base => base === '000000';

function replacement(hex, context) {
  const {base, alpha} = parse(hex);
  let token;
  if (isInk(base) && alpha < 1) {
    // Em box-shadow/drop-shadow é sombra; em background é o scrim do diálogo.
    token = /shadow/.test(context) ? 'shadow-ink' : 'scrim';
    if (token === 'shadow-ink') return 'var(--hc-shadow-ink)';
  } else {
    token = MAP[base];
  }
  if (!token) return null;
  if (alpha >= 1) return `var(--hc-${token})`;
  const pct = Math.round(alpha * 10000) / 100;
  return `color-mix(in srgb, var(--hc-${token}) ${pct}%, transparent)`;
}

const FILES = ['src/grid.css', 'src/dashboard.css', 'src/grid-motion.css'];
const unmapped = new Map();
let changed = 0;

for (const file of FILES) {
  const original = readFileSync(file, 'utf8');
  // A camada 1 fica no topo de grid.css e deve manter seus hexes.
  const marker = '\n@font-face';
  const cut = file.endsWith('grid.css') && original.includes(marker)
    ? original.indexOf(marker) : 0;
  const head = original.slice(0, cut);
  const body = original.slice(cut);

  const next = body.replace(/#[0-9a-fA-F]{3,8}\b/g, (hex, offset) => {
    // Contexto: a declaração em que o hex está, para distinguir sombra de fundo.
    const from = body.lastIndexOf(';', offset) + 1;
    const context = body.slice(Math.max(from, offset - 90), offset);
    const out = replacement(hex, context);
    if (!out) {
      unmapped.set(hex.toLowerCase(), (unmapped.get(hex.toLowerCase()) || 0) + 1);
      return hex;
    }
    changed++;
    return out;
  });

  if (!DRY) writeFileSync(file, head + next);
}

if (unmapped.size) {
  console.error('CORES NAO MAPEADAS:');
  for (const [h, n] of [...unmapped].sort((a, b) => b[1] - a[1])) {
    console.error(`  ${h}  ×${n}`);
  }
  process.exit(1);
}
console.log(`${changed} literais convertidos${DRY ? ' (dry-run, nada gravado)' : ''}`);
