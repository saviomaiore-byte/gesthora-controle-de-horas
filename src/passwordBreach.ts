// Checagem de senha vazada no navegador (HaveIBeenPwned, k-anonimato).
// Só os 5 primeiros caracteres do SHA-1 saem do navegador; a comparação do
// restante é local. Paliativo do plano gratuito do Supabase, que não oferece
// a checagem no servidor: protege quem usa o site, não chamadas diretas à API
// (ver docs/PLANO-ACAO-SEGURANCA.md, Fase 3).

type FetchLike = (url: string, init: {headers: Record<string, string>}) =>
  Promise<{ok: boolean; status: number; text(): Promise<string>}>;

const RANGE_URL = 'https://api.pwnedpasswords.com/range/';

async function sha1Hex(text: string): Promise<string> {
  const digest = await globalThis.crypto.subtle.digest('SHA-1', new TextEncoder().encode(text));
  return Array.from(new Uint8Array(digest), b => b.toString(16).padStart(2, '0')).join('').toUpperCase();
}

/**
 * Quantas vezes a senha aparece em vazamentos públicos.
 * 0 = não encontrada; null = não foi possível checar (falha aberta: a
 * indisponibilidade do serviço nunca impede o usuário de trocar a senha).
 */
export async function senhaVazada(password: string, fetchImpl: FetchLike = (url, init) => fetch(url, init)): Promise<number | null> {
  if (!password) return null;
  try {
    const hash = await sha1Hex(password);
    const prefix = hash.slice(0, 5), suffix = hash.slice(5);
    const response = await fetchImpl(RANGE_URL + prefix, {headers: {'Add-Padding': 'true'}});
    if (!response.ok) return null;
    for (const line of (await response.text()).split(/\r?\n/)) {
      const [candidate, count] = line.trim().split(':');
      if (candidate && candidate.toUpperCase() === suffix) return Number(count) || 0;
    }
    return 0;
  } catch {
    return null;
  }
}

const MENSAGEM_VAZADA = 'Esta senha já apareceu em vazamentos de dados públicos. Por segurança, escolha outra senha.';

export class SenhaVazadaError extends Error {
  readonly ocorrencias: number;
  constructor(ocorrencias: number) {
    super(MENSAGEM_VAZADA);
    this.name = 'SenhaVazadaError';
    this.ocorrencias = ocorrencias;
  }
}

/** Mensagem em português para senha recusada (checagem local ou weak_password do Supabase); null se o erro for outro. */
export function mensagemSenhaRecusada(error: unknown): string | null {
  if (error instanceof SenhaVazadaError) return error.message;
  const e = error as {code?: string; reasons?: string[]} | null;
  if (!e || e.code !== 'weak_password') return null;
  const reasons = e.reasons ?? [];
  if (reasons.includes('pwned')) return MENSAGEM_VAZADA;
  if (reasons.includes('length')) return 'A senha é curta demais. Use pelo menos 10 caracteres.';
  if (reasons.includes('characters')) return 'A senha precisa ter letras minúsculas, maiúsculas e números.';
  return 'A senha é fraca demais. Escolha uma senha mais longa e menos previsível.';
}
