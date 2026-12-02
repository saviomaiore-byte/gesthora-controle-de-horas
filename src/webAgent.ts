import type {Connection,PassiveOverlap} from './extension';

type Session = {access_token:string;user:{id:string}};
type Result = {data:unknown;error:unknown};
type Dependencies = {
  request:typeof fetch;
  rpc:(name:string,args?:Record<string,unknown>)=>PromiseLike<Result>;
  storage:Pick<Storage,'getItem'|'setItem'|'removeItem'>;
};
type Reply = {protocol?:number;ok?:boolean;state?:string;attempt_id?:string;secret_hash?:string;
  device_id?:string;credential_id?:string;user_id?:string;last_sync_at?:string;sync_state?:string;
  periods?:PassiveOverlap[]};
const endpoint='http://127.0.0.1:5601/v2/device/';
const consentKey=(id:string)=>`hour-counter:native-consent:${id}`;
const failure=(state:Connection['state'],error:string):Connection=>({ok:false,state,error,pending:0,transport:'web'});

export function createWebAgentClient(deps:Dependencies) {
  const request=deps.request;
  let session:Session|null=null,epoch=0;
  let controller=new AbortController();
  let connecting:Promise<Connection>|null=null;
  const consent=()=>Boolean(session&&deps.storage.getItem(consentKey(session.user.id))==='native-v1');
  function current(version:number) {
    if(version!==epoch||!session)throw new Error('sessionChanged');
  }
  async function local(path:string,body:Record<string,unknown>,version:number):Promise<Reply> {
    current(version);
    const response=await request(endpoint+path,{
      method:'POST',headers:{'Content-Type':'application/json',Authorization:'Bearer '+session!.access_token},
      body:JSON.stringify(body),credentials:'omit',redirect:'error',
      signal:AbortSignal.any([controller.signal,AbortSignal.timeout(10000)])
    });
    current(version);
    if(response.status===404)throw new Error('needsUpdate');
    if(response.status===401)throw new Error('sessionExpired');
    const data=await response.json() as Reply;
    current(version);
    if(!response.ok)throw new Error(data.state||'technicalError');
    if(data.protocol!==2)throw new Error('needsUpdate');
    return data;
  }
  function describe(error:unknown):Connection {
    const reason=error instanceof Error?error.message:'';
    if(reason==='needsUpdate')return failure('technicalError','Atualize o agente pelo instalador desta página para conectar pelo site.');
    if(reason==='sessionExpired'||reason==='sessionChanged')return failure('sessionExpired','Entre na sua conta para conectar este computador.');
    if(reason==='incompatibleAccount')return failure('incompatibleAccount','Este computador está vinculado a outra conta. Use a conta correspondente.');
    if(reason==='revoked')return {...failure('needsConsent','O vínculo foi revogado. Autorize novamente para conectar.'),deviceState:'revoked'};
    if(reason==='serverAuthorization')return failure('technicalError','O servidor não autorizou o vínculo. Confira o perfil ativo e se outro computador já está vinculado.');
    if(reason==='technicalError')return failure('technicalError','O agente não conseguiu verificar a conta. Confira a conexão com a internet e tente novamente.');
    return failure('agentUnavailable','Não foi possível acessar o agente. Abra o GestHora para Windows e permita o acesso à rede local nas configurações deste site.');
  }
  function state(data:Reply):Connection {
    if(data.state==='active'&&(!data.user_id||!data.device_id||!data.credential_id))return describe(new Error('technicalError'));
    if(data.user_id&&data.user_id!==session?.user.id)return describe(new Error('incompatibleAccount'));
    if(data.state==='revoked'){
      deps.storage.removeItem(consentKey(session!.user.id));
      return describe(new Error('revoked'));
    }
    const active=data.ok===true&&data.state==='active'&&Boolean(data.credential_id);
    return {ok:active,state:active?'connected':'pairing',transport:'web',pending:0,
      nativeConsent:consent(),paired:active,credentialId:data.credential_id,device:data.device_id,
      lastSyncAt:data.last_sync_at,syncState:data.sync_state,deviceState:data.state,
      error:active?undefined:'Autorize o vínculo deste computador para iniciar a sincronização.'};
  }
  async function check():Promise<Connection> {
    if(!session)return describe(new Error('sessionExpired'));
    if(!consent())return failure('needsConsent','Autorize o registro de aplicativos e tempo ativo para conectar o agente.');
    const version=epoch;
    try{return state(await local('status',{},version))}catch(error){
      const result=describe(error);
      if(version===epoch&&session){
        // Cloud state enables owner revocation even when the local machine is offline.
        const cloud=await Promise.resolve(deps.rpc('get_capture_device_status')).catch(()=>({data:null,error:true}));
        if(version!==epoch||!session)return describe(new Error('sessionChanged'));
        const binding=cloud?.data as Reply|null;
        if(binding?.credential_id)result.credentialId=binding.credential_id;
        if(result.deviceState==='revoked')deps.storage.removeItem(consentKey(session.user.id));
      }
      return result;
    }
  }
  async function connect(consented:boolean):Promise<Connection> {
    if(!session)return describe(new Error('sessionExpired'));
    if(!consented)return failure('needsConsent','Autorize o registro de aplicativos e tempo ativo.');
    if(connecting)return connecting;
    const version=epoch,userId=session.user.id;
    const task=(async()=>{
      try {
        const attempt=await local('prepare',{consent:true},version);
        if(!attempt.attempt_id||!attempt.device_id||!attempt.secret_hash)throw new Error('needsUpdate');
        const {data,error}=await deps.rpc('authorize_capture_device',{
          p_device:attempt.device_id,p_attempt:attempt.attempt_id,p_secret_hash:attempt.secret_hash,p_consent_version:'native-v1'
        });
        current(version);
        if(error||!(data as Reply)?.ok)throw new Error('serverAuthorization');
        await local('activate',{attempt_id:attempt.attempt_id},version);
        const verified=await local('status',{},version);
        current(version);
        if(verified.ok&&verified.state==='active'&&verified.user_id===userId)deps.storage.setItem(consentKey(userId),'native-v1');
        return state(verified);
      }catch(error){return describe(error)}
    })();
    connecting=task;
    try{return await task}finally{if(connecting===task)connecting=null}
  }
  async function revoke(credentialId:string) {
  if(!session)throw new Error('Entre na sua conta para desvincular.');

  epoch++;
  controller.abort();
  controller=new AbortController();
  connecting=null;

  const version=epoch,userId=session.user.id;
    const {data,error}=await deps.rpc('revoke_capture_device',{p_credential:credentialId});
    current(version);
    if(error||!(data as Reply)?.ok)throw new Error('Não foi possível revogar o vínculo. Tente novamente.');
    deps.storage.removeItem(consentKey(userId));
    // Best effort local acknowledgement; server already blocks all new uploads.
    try{await local('status',{},version)}catch{/* Agent can acknowledge on its next heartbeat. */}
  }
  async function passiveOverlaps(day:string):Promise<PassiveOverlap[]> {
   if(!session||!consent())return [];
   try {
    const result=await local('passive-overlaps',{day},epoch);
    return Array.isArray(result.periods)?result.periods:[];
   }catch{return []}
  }
  async function choosePassiveOverlap(day:string,id:number,choice:'foreground'|'media'):Promise<boolean> {
   if(!session||!consent())return false;
   try{return (await local('passive-overlaps/choose',{day,id,choice},epoch)).ok===true}
   catch{return false}
  }
  return {check,connect,revoke,passiveOverlaps,choosePassiveOverlap,setSession(next:Session|null){
    if(next?.user.id!==session?.user.id){epoch++;controller.abort();controller=new AbortController();connecting=null}
    session=next;
  }};
}
