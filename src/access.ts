/** UI guard only. Database access must independently be enforced with RLS. */
export function accessDecision(signedIn:boolean,profile:{active:boolean;role:string}|null,path:string){
 if(!signedIn)return 'login';
 if(!profile?.active)return 'inactive';
 if((path==='/administracao'||path==='/equipamentos')&&profile.role!=='admin')return 'forbidden';
 if((path==='/equipe'||path.startsWith('/equipe/'))&&profile.role!=='admin'&&profile.role!=='manager')return 'forbidden';
 return 'allow';
}
