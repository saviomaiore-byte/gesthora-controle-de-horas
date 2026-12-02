import {build,loadEnv} from 'vite';
import {validateExtensionConfig} from './extension-config.mjs';
import {paginasDaExtensao} from './extension-html.mjs';
import {readFile,writeFile,rm} from 'node:fs/promises';
import {resolve,dirname} from 'node:path';
import {fileURLToPath} from 'node:url';

// Resolve from the script location. On Windows network shares, run through a
// mapped drive (cmd pushd) because Vite/Rollup cannot resolve UNC entry modules.
const root=resolve(dirname(fileURLToPath(import.meta.url)),'..');
const extension=resolve(root,'connector/browser-extension');
const env=loadEnv('production',root,'VITE_');
if(!env.VITE_SUPABASE_PUBLISHABLE_KEY) throw new Error('Configure a chave pública do banco antes do build.');
if(env.VITE_WEB_APP_URL !== 'https://app.exemplo.com.br') throw new Error('Configure a página de produção do GestHora antes do build da extensão.');
const manifest=JSON.parse(await readFile(resolve(extension,'manifest.json'),'utf8'));
const backgroundSource=await readFile(resolve(extension,'background.js'),'utf8');
const authStorageKey='sb-'+new URL(env.VITE_SUPABASE_URL).hostname.split('.')[0]+'-auth-token';
if(!backgroundSource.includes("const SUPABASE_URL = '"+env.VITE_SUPABASE_URL+"';") ||
   !backgroundSource.includes("const SUPABASE_KEY = '"+env.VITE_SUPABASE_PUBLISHABLE_KEY+"';") ||
   !backgroundSource.includes("const AUTH_STORAGE_KEY = '"+authStorageKey+"';")) {
  throw new Error('A autorizacao automatica da extensao precisa usar o mesmo banco e a mesma chave publica do site.');
}
const collectorSource=await readFile(resolve(root,'connector/hour_counter.py'),'utf8');
const {hostPermissions}=validateExtensionConfig({supabaseUrl:env.VITE_SUPABASE_URL,collectorSource,manifest});
// Only this generated application directory is replaced. Collector files stay intact.
await build({root,base:'./',build:{outDir:resolve(extension,'app'),emptyOutDir:true}});
// The Windows installer belongs to the website, not the Edge extension package.
await rm(resolve(extension,'app/downloads'),{recursive:true,force:true});
// Idem para o .htaccess de public/: ele existe para o Apache que serve o site
// (rota de SPA) e não tem função nenhuma dentro da extensão, onde só ocuparia
// espaço e exporia configuração de servidor no pacote enviado à loja.
await rm(resolve(extension,'app/.htaccess'),{force:true});
const html=await readFile(resolve(extension,'app/index.html'),'utf8');
// A CSP padrão do Manifest V3 bloqueia <script> inline: o tema e o hash inicial
// do painel vão para arquivos .js (ver scripts/extension-html.mjs).
const paginas=paginasDaExtensao(html);
await writeFile(resolve(extension,'app/index.html'),paginas.appIndex);
await writeFile(resolve(extension,'app/tema.js'),paginas.temaJs);
await writeFile(resolve(extension,'options.html'),paginas.options);
await writeFile(resolve(extension,'options-boot.js'),paginas.optionsBootJs);
manifest.host_permissions=hostPermissions;
await writeFile(resolve(extension,'manifest.json'),JSON.stringify(manifest,null,2)+'\n');
console.log('Extensão pronta em connector/browser-extension. Versão '+manifest.version+'.');
