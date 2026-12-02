// Monta as páginas HTML da extensão a partir do index.html gerado pelo Vite.
// A CSP padrão do Manifest V3 (script-src 'self') bloqueia <script> inline,
// então todo código inline vai para arquivos .js carregados antes do módulo.

const INLINE = /<script>([\s\S]*?)<\/script>/g;

// chrome.runtime.openOptionsPage() abre a página sem hash, e o app inicia em
// '/', que é a landing pública. Definir o hash antes do módulo (que é adiado)
// faz o HashRouter já nascer na rota do painel, sem recarregar a página.
const BOOT_HASH = 'if(!location.hash)location.hash="#/minha-conta";';

export function paginasDaExtensao(appHtml) {
  const corpos = [...appHtml.matchAll(INLINE)].map(m => m[1].trim());
  const temaJs = corpos.join('\n') + '\n';
  let primeiro = true;
  const trocar = src => () => {
    const tag = primeiro ? `<script src="${src}"></script>` : '';
    primeiro = false;
    return tag;
  };

  primeiro = true;
  const appIndex = appHtml.replace(INLINE, trocar('./tema.js'));

  primeiro = true;
  let options = appHtml.replace(INLINE, trocar('./options-boot.js')).replaceAll('./assets/', './app/assets/');
  if (!corpos.length) options = options.replace('</head>', '  <script src="./options-boot.js"></script>\n</head>');
  const optionsBootJs = (corpos.length ? temaJs : '') + BOOT_HASH + '\n';

  return {appIndex, temaJs, options, optionsBootJs};
}
