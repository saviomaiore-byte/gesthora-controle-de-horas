/**
 * Gera a camada 1 (html[data-hc-theme]) a partir de uma tabela única, para que
 * os três temas fiquem em lockstep: um token que falte em um tema é erro de
 * build, não uma cor herdada por acidente.
 *
 * Imprime o CSS em stdout. Ver docs/superpowers/plans/2026-10-05-ciclo-temas-cor.md.
 */

const MIX = (t, p) => `color-mix(in srgb, var(--hc-${t}) ${p}%, transparent)`;

// token: [blue, red (legado), white, black]
const P = {
  // ── Superfícies ──
  'bg-page':      ['#020406', '#12050a', '#f3e9db', '#000000'],
  'bg-panel':     ['#080d11', '#1c080e', '#fffdf8', '#0a0a0a'],
  'bg-card':      ['#0a1419', '#250b14', '#fffaf1', '#121212'],
  'bg-card-alt':  ['#0d1a20', '#2d0f19', '#f8f0e3', '#171717'],
  'bg-raised':    ['#102027', '#37131f', '#ede0cc', '#1e1e1e'],
  'bg-inset':     ['#10262b', '#3d1522', '#e4d4ba', '#242424'],
  'bg-void':      ['#000000', '#000000', '#fffaf1', '#000000'],

  // Texto SOBRE o acento (botao primario). Inverte com a luminancia do acento:
  // escuro sobre o ciano/vermelho, claro sobre o terracota do tema quente.
  // Sem isto, o tema quente teria texto quase-preto sobre fundo quase-preto.
  'on-accent':    ['#001315', '#0d0204', '#faf1e3', '#0a0a0a'],

  // Scrim de modal: escuro nos quatro temas. Um backdrop claro no tema quente
  // não separaria o diálogo da página.
  'scrim':        ['#000000', '#120306', '#1f140c', '#000000'],
  // Brilho de aresta superior. No claro, vira uma linha escura discreta.
  'sheen':        ['#ffffff', '#ffd9dc', '#2b1d12', '#ffffff'],

  // ── Bordas ──
  'line':         ['#161c1e', '#35101a', '#e6d7bf', '#1f1f1f'],
  'line-soft':    ['#17282d', '#451622', '#d8c4a3', '#2b2b2b'],
  'line-strong':  ['#16343e', '#571c2b', '#b89b72', '#393939'],
  'line-accent':  ['#24535a', '#7f2838', '#8a6b45', '#4b4b4b'],
  'line-bright':  ['#365256', '#9e3344', '#6e5438', '#5c5c5c'],

  // ── Texto ──
  'text':         ['#e2e9ea', '#f8e6e9', '#3a2a1b', '#ededed'],
  'text-soft':    ['#a9babc', '#ddb4bb', '#4f3c28', '#c8c8c8'],
  'text-muted':   ['#91a4a9', '#c08c95', '#6b5640', '#9b9b9b'],
  'text-dim':     ['#859094', '#a9777f', '#7c6750', '#838383'],
  'text-faint':   ['#71888c', '#8f626a', '#7d6a53', '#6c6c6c'],

  // ── Acento ──
  'accent-deep':  ['#07777e', '#941a27', '#5c2e14', '#777777'],
  'accent':       ['#09bcbc', '#e0303c', '#a8502a', '#bababa'],
  'accent-bright':['#00d4df', '#ff4a55', '#7d3a1e', '#e5e5e5'],
  'accent-hot':   ['#06e1e3', '#ff6b74', '#3d1c0d', '#f6f6f6'],
  'accent-pale':  ['#91e0db', '#ff9ba1', '#8a6b45', '#d4d4d4'],
  'accent-wash':  ['#d8f7ff', '#ffd9dc', '#c9a876', '#f1f1f1'],
  // Destaque sólido pedido para o aviso "captura ativa": a cor dos botões em
  // cada tema, exceto o preto, onde pediram branco em vez do cinza do acento
  // (mais contraste contra o fundo preto do que o próprio --hc-accent dali).
  'scopebar-bg':  ['#09bcbc', '#e0303c', '#a8502a', '#ffffff'],

  // ── Status ──
  'ok':           ['#00e6a6', '#3fd49a', '#5c7a33', '#5fd3a4'],
  'ok-soft':      ['#4ad6b3', '#6fe0b5', '#74903f', '#8ae0bf'],
  // ok-bg/warn-bg no creme eram quase brancos (#eef2df/#f7ecd2), quase sem
  // diferença do fundo da página (#f3e9db) — um aviso "ativo" ficava apagado
  // perto do mesmo box nos temas escuros, que são bem mais saturados. Mais
  // densos aqui pra ter o mesmo peso visual nos três temas.
  'ok-bg':        ['#062a2c', '#06291f', '#dfeac2', '#0d1f18'],
  'warn':         ['#eaba67', '#f0b85f', '#96701a', '#d9b776'],
  'warn-soft':    ['#f5b274', '#f7cd8c', '#ad7f24', '#e8cb9c'],
  'warn-bg':      ['#1d1708', '#2b1c09', '#f2e0ae', '#201a0e'],
  'danger':       ['#f16c6c', '#ff5c7a', '#a82f28', '#e98080'],
  'danger-soft':  ['#e8879b', '#ff8fa4', '#c04536', '#f0a3a3'],
  'danger-bg':    ['#2a0f12', '#3d0c1c', '#f7e3da', '#241214'],

  // ── Bloco de código ──
  'code-dim':     ['#758b8f', '#9a7279', '#7c6750', '#838383'],
  'code-pink':    ['#e8879b', '#ff9bb0', '#96415f', '#dba0b2'],
  'code-yellow':  ['#d4c87d', '#e0c98a', '#7a6414', '#d2cb94'],

  // ── Mascote ──
  'bot-shell-hi': ['#ffffff', '#ffa7ad', '#fff8ec', '#6e6e6e'],
  'bot-shell-mid':['#dce9eb', '#e8454f', '#f0e3cc', '#4a4a4a'],
  'bot-shell-lo': ['#829da3', '#91202b', '#c2a476', '#262626'],
  'bot-face-hi':  ['#173840', '#3d0f18', '#4a3522', '#161616'],
  'bot-face-lo':  ['#02090c', '#15040a', '#2b1d12', '#060606'],
  'bot-body-hi':  ['#19404a', '#4d1420', '#6b5036', '#2e2e2e'],
  'bot-body-lo':  ['#081317', '#1c070e', '#3c2b1a', '#111111'],
  'bot-eye':      ['#39eee5', '#ff6b74', '#f0e3cc', '#c9c9c9'],
  'bot-ring':     ['#00e3e6', '#ff4a55', '#a8824f', '#9f9f9f'],
  'bot-seam':     ['#31616a', '#91202b', '#a68a5c', '#454545'],
};

// Tokens derivados: dependem de --hc-accent, então são expressões, não hexes.
// É aqui que o tema branco troca luz por sombra.
const DERIVED = {
  'glow-soft': [
    MIX('accent', 13), MIX('accent', 13),
    'rgba(58,42,27,.08)', MIX('accent', 13),
  ],
  'glow-strong': [
    MIX('accent', 33), MIX('accent', 33),
    'rgba(58,42,27,.20)', MIX('accent', 28),
  ],
  'shadow-card': [
    `0 0 16px ${MIX('accent', 6)}`, `0 0 16px ${MIX('accent', 6)}`,
    '0 1px 3px rgba(58,42,27,.10)', `0 0 16px ${MIX('accent', 8)}`,
  ],
  'shadow-raised': [
    `0 0 23px ${MIX('accent', 33)}`, `0 0 23px ${MIX('accent', 33)}`,
    '0 4px 14px rgba(58,42,27,.16)', `0 0 23px ${MIX('accent', 22)}`,
  ],
  'shadow-ink': [
    'rgba(0,0,0,.50)', 'rgba(0,0,0,.50)',
    'rgba(58,42,27,.14)', 'rgba(0,0,0,.60)',
  ],
  // Textura e scanner: densidade muda com o tema, não só matiz. A 10% sobre
  // o tema quente a scanline vira hachura marrom suave sobre a página inteira.
  'texture-ink': [
    'rgba(18,52,55,.10)', 'rgba(60,16,26,.12)',
    'rgba(58,42,27,.045)', 'rgba(255,255,255,.05)',
  ],
  'texture-step': ['4px', '4px', '5px', '4px'],
  'scan-tint': [
    MIX('accent', 22), MIX('accent', 22),
    'rgba(58,42,27,.06)', MIX('accent', 14),
  ],
  // No tema quente a borda do feixe some: no escuro ela é o fio de luz que
  // define o scanner, em fundo claro só produz um risco sujo.
  'scan-edge': [
    'rgba(104,230,230,.55)', MIX('accent-bright', 55),
    'transparent', MIX('accent', 38),
  ],
  'color-scheme': ['dark', 'dark', 'light', 'dark'],
  'theme-color': ['#020406', '#12050a', '#f3e9db', '#000000'],
};

const THEMES = [
  ['blue', 0],
  ['white', 2],
  ['black', 3],
];

function block(selector, index, note) {
  const lines = [`${selector}{`];
  if (note) lines.push(`  /* ${note} */`);
  for (const [name, values] of Object.entries(P)) {
    lines.push(`  --hc-${name}:${values[index]};`);
  }
  for (const [name, values] of Object.entries(DERIVED)) {
    lines.push(`  --hc-${name}:${values[index]};`);
  }
  lines.push('  color-scheme:var(--hc-color-scheme);');
  lines.push('}');
  return lines.join('\n');
}

const out = [
  '/* ─────────────────────────────────────────────────────────────────────────',
  '   Camada 1: paletas de cor. Gerado por scripts/gen-palettes.mjs — editar lá.',
  '   Os dois escopos de variáveis existentes (:root da página pública e',
  '   .hc-dashboard do painel) são aliases desta camada e mantêm os nomes e os',
  '   significados que sempre tiveram, inclusive onde divergem de propósito.',
  '   ───────────────────────────────────────────────────────────────────────── */',
  block('html:not([data-hc-theme])', 0,
    'Sem atributo (JS off, ou falha do script de pré-pintura): azul.'),
  ...THEMES.map(([theme, paletteIndex]) => block(`html[data-hc-theme="${theme}"]`, paletteIndex)),
].join('\n');

process.stdout.write(out + '\n');

// Conferência: mantém o slot legado nos dados, mas só gera as três paletas ativas.
for (const [name, v] of [...Object.entries(P), ...Object.entries(DERIVED)]) {
  if (v.length !== 4) throw new Error(`--hc-${name}: ${v.length} valores, esperado 4 (blue, legado, white, black)`);
}
process.stderr.write(`${Object.keys(P).length + Object.keys(DERIVED).length} tokens × 3 temas\n`);
