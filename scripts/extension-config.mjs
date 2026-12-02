const PRIMARY_ORIGIN = 'https://SEU-PROJETO.supabase.co';
export function validateExtensionConfig({supabaseUrl,collectorSource,manifest}) {
  if (!supabaseUrl) throw new Error('Configure VITE_SUPABASE_URL antes de gerar a extensão.');
  const url = new URL(supabaseUrl);
  if (url.origin !== PRIMARY_ORIGIN || url.username || url.password || url.search || url.hash || url.pathname !== '/') throw new Error('O pacote deve usar o banco da extensão publicada.');
  const collectorUrl = collectorSource.match(/^SUPABASE\s*=\s*['"]([^'"]+)['"]/m)?.[1];
  if (collectorUrl !== PRIMARY_ORIGIN) throw new Error('Frontend e conector apontam para bancos diferentes.');
  if (!/^\d+\.\d+\.\d+(?:\.\d+)?$/.test(manifest?.version || '')) throw new Error('Versão inválida no manifesto.');
  return {origin:PRIMARY_ORIGIN,hostPermissions:['http://127.0.0.1:5601/*',PRIMARY_ORIGIN+'/*']};
}
