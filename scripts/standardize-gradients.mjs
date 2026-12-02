/**
 * Padroniza gradientes do mascote em todos os temas.
 * Cada tema segue o padrão: tom-claro → tom-médio → tom-escuro
 * mantendo a cor de acento de cada tema.
 */

// Cores de acento por tema
const ACCENTS = {
  blue: { base: '#09bcbc', accent: '#09bcbc' },
  red: { base: '#e0303c', accent: '#ff4a55' },
  white: { base: '#2b393e', accent: '#2b393e' },
  black: { base: '#bababa', accent: '#00d9df' },
};

// Padrão do tema azul (referência)
const BLUE_REFERENCE = {
  'shell-hi': '#ffffff',  // Branco muito claro
  'shell-mid': '#dce9eb', // Cinza-ciano claro
  'shell-lo': '#829da3',  // Cinza-ciano escuro
};

// Função para converter hex para RGB
function hexToRgb(hex) {
  const result = /^#?([a-f\d]{2})([a-f\d]{2})([a-f\d]{2})$/i.exec(hex);
  return result
    ? [parseInt(result[1], 16), parseInt(result[2], 16), parseInt(result[3], 16)]
    : null;
}

// Função para converter RGB para Hex
function rgbToHex(r, g, b) {
  return (
    '#' +
    [r, g, b]
      .map((x) => {
        const hex = x.toString(16);
        return hex.length === 1 ? '0' + hex : hex;
      })
      .join('')
  );
}

// Função para misturar duas cores (RGB)
function mixColors(color1Hex, color2Hex, mix) {
  const [r1, g1, b1] = hexToRgb(color1Hex);
  const [r2, g2, b2] = hexToRgb(color2Hex);
  return rgbToHex(
    Math.round(r1 + (r2 - r1) * mix),
    Math.round(g1 + (g2 - g1) * mix),
    Math.round(b1 + (g2 - b1) * mix)
  );
}

// Gerar 3 tons para cada tema
function generateGradient(accentHex, themeName) {
  const white = '#ffffff';
  const black = '#000000';

  // Padrão: shell-hi (muito claro), shell-mid (médio), shell-lo (escuro)
  let shellHi, shellMid, shellLo;

  if (themeName === 'white') {
    // Tema branco: usar tons escuros
    shellHi = white;
    shellMid = mixColors(accentHex, white, 0.5); // 50% accent + white
    shellLo = mixColors(accentHex, black, 0.3); // 70% accent + 30% black
  } else if (themeName === 'black') {
    // Tema preto: cinzas + acento ciano
    shellHi = '#e8e8e8'; // Cinza muito claro
    shellMid = '#a3a3a3'; // Cinza médio
    shellLo = '#5a5a5a'; // Cinza escuro
  } else {
    // Temas azul e vermelho: seguir padrão azul (branco → pastel → dark)
    shellHi = white;
    shellMid = mixColors(accentHex, white, 0.5); // 50% accent + 50% white (pastel desaturado)
    shellLo = mixColors(accentHex, black, 0.3); // 70% accent + 30% black (dark saturado)
  }

  return { shellHi, shellMid, shellLo };
}

// Gerar CSS para cada tema
console.log('/* Gradientes padronizados (azul → médio → escuro) para cada tema */\n');

for (const [theme, colors] of Object.entries(ACCENTS)) {
  const gradient = generateGradient(colors.accent, theme);

  console.log(`html[data-hc-theme="${theme}"] {`);
  console.log(`  --hc-bot-shell-hi: ${gradient.shellHi};`);
  console.log(`  --hc-bot-shell-mid: ${gradient.shellMid};`);
  console.log(`  --hc-bot-shell-lo: ${gradient.shellLo};`);
  console.log(`}`);
  console.log();
}

// Resumo
console.log('\n/* Resumo dos gradientes gerados */');
for (const [theme, colors] of Object.entries(ACCENTS)) {
  const gradient = generateGradient(colors.accent, theme);
  console.log(
    `${theme}: shell-hi=${gradient.shellHi} | shell-mid=${gradient.shellMid} | shell-lo=${gradient.shellLo}`
  );
}
