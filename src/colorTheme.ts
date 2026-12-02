/**
 * Ciclo de temas de cor do GestHora.
 *
 * Esta preferência é só aparência: não se mistura com sessão, consentimento
 * nem estado do agente. Site e extensão têm origens separadas, então a escolha
 * NÃO sincroniza entre os dois nem entre dispositivos.
 */

export type ColorTheme = 'blue' | 'white' | 'black';

export const THEME_ORDER = ['blue', 'white', 'black'] as const satisfies readonly ColorTheme[];

export const THEME_LABELS: Record<ColorTheme, string> = {
  blue: 'Azul',
  white: 'Creme',
  black: 'Preto',
};

/** Cor da barra do navegador por tema; espelha --hc-theme-color do CSS. */
export const THEME_COLORS: Record<ColorTheme, string> = {
  blue: '#020406',
  white: '#f3e9db',
  black: '#000000',
};

export const THEME_STORAGE_KEY = 'hour-counter-color-theme-v1';

export const DEFAULT_THEME: ColorTheme = 'blue';

export function isColorTheme(value: unknown): value is ColorTheme {
  return typeof value === 'string' && (THEME_ORDER as readonly string[]).includes(value);
}

export function nextColorTheme(current: ColorTheme): ColorTheme {
  const at = THEME_ORDER.indexOf(current);
  // indexOf devolve -1 para um valor desconhecido: o ciclo reinicia em vez de travar.
  return THEME_ORDER[(at + 1) % THEME_ORDER.length] ?? DEFAULT_THEME;
}

/** Nunca lança: storage bloqueado ou valor corrompido caem no padrão. */
export function readColorTheme(storage?: Pick<Storage, 'getItem'>): ColorTheme {
  try {
    const store = storage ?? globalThis.localStorage;
    const raw = store?.getItem(THEME_STORAGE_KEY);
    return isColorTheme(raw) ? raw : DEFAULT_THEME;
  } catch {
    return DEFAULT_THEME;
  }
}

/** Nunca lança: cota cheia não pode impedir a troca em memória. */
export function writeColorTheme(theme: ColorTheme, storage?: Pick<Storage, 'setItem'>): void {
  try {
    (storage ?? globalThis.localStorage)?.setItem(THEME_STORAGE_KEY, theme);
  } catch {
    /* a preferência não persiste; a sessão atual segue no tema escolhido */
  }
}

export function applyColorTheme(theme: ColorTheme, doc?: Document): void {
  const target = doc ?? globalThis.document;
  if (!target) return;
  target.documentElement.setAttribute('data-hc-theme', theme);
  const meta = target.querySelector('meta[name="theme-color"]');
  if (meta) (meta as HTMLMetaElement).content = THEME_COLORS[theme];
}
