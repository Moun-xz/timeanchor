import test from 'node:test';
import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';
import { service } from './service.mjs';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
test('accounts, revision conflicts, backup ownership, persistence, deletion and revocation', async t=>{
  const dir=mkdtempSync(join(tmpdir(),'timeanchor-test-'));
  const file=join(dir,'accounts.sqlite');
  let s,base;
  async function start(){
    s=service(file);
    await new Promise(r=>s.listen(0,'127.0.0.1',r));
    base='http://127.0.0.1:'+s.address().port+'/timeanchor/v1/';
  }
  const stop=()=>new Promise(r=>s.close(r));
  await start();
  t.after(async()=>{await stop();rmSync(dir,{recursive:true,force:true})});
  async function call(action,method,code,data,token,rev) {
    let headers={};
    if(token)headers.authorization='Bearer '+token;
    if(rev!==undefined)headers['x-revision']=String(rev);
    if(data)headers['content-type']=Buffer.isBuffer(data)?'application/octet-stream':'application/json';
    const r=await fetch(base+action,{method,headers,body:Buffer.isBuffer(data)?data:data?JSON.stringify(data):undefined});
    assert.equal(r.status,code,method+' '+action);
    return r.headers.get('content-type')==='application/octet-stream'?Buffer.from(await r.arrayBuffer()):r.json();
  }
  const credentials=name=>({name,credential:randomBytes(32).toString('hex')});
  const first=credentials('study_1'),second=credentials('study_2');
  await call('register','POST',400,{name:'bad',credential:'invalid'});
  const a=await call('register','POST',200,first);
  await call('register','POST',409,first);
  await call('login','POST',401,credentials(first.name));
  const b=await call('register','POST',200,second);
  const sample=Buffer.concat([Buffer.from('TAB1'),randomBytes(256)]);
  await call('backup','GET',401);
  await call('backup','PUT',400,Buffer.alloc(128),a.token,0);
  await call('backup','PUT',409,sample,a.token);
  const pair=await Promise.all([0,1].map(()=>fetch(base+'backup',{method:'PUT',headers:{authorization:'Bearer '+a.token,'content-type':'application/octet-stream','x-revision':'0'},body:sample})));
  assert.deepEqual(pair.map(r=>r.status).sort(),[200,409]);
  await call('backup','GET',404,null,b.token);
  assert.deepEqual(await call('backup','GET',200,null,a.token),sample);
  await call('logout','POST',200,null,a.token);
  await call('me','GET',401,null,a.token);
  await stop();await start();
  const next=await call('login','POST',200,first);
  assert.equal(next.id,a.id);assert.equal(next.rev,1);
  assert.deepEqual(await call('backup','GET',200,null,next.token),sample);
  await call('account','DELETE',403,second,next.token);
  await call('account','DELETE',200,first,next.token);
  await call('me','GET',401,null,next.token);
  await call('login','POST',401,first);
  const fresh=await call('register','POST',200,first);
  assert.notEqual(fresh.id,a.id);assert.equal(fresh.rev,0);
  await call('me','GET',200,null,b.token);
});

test('email registration, recovery setup, wrapped keys and password reset', async t=>{
  const dir=mkdtempSync(join(tmpdir(),'timeanchor-recovery-'));
  const file=join(dir,'accounts.sqlite');
  const s=service(file);
  await new Promise(r=>s.listen(0,'127.0.0.1',r));
  const base='http://127.0.0.1:'+s.address().port+'/timeanchor/v1/';
  t.after(async()=>{await new Promise(r=>s.close(r));rmSync(dir,{recursive:true,force:true})});
  const call=async(action,method,code,data,token)=>{
    const headers={};
    if(token)headers.authorization='Bearer '+token;
    if(data)headers['content-type']='application/json';
    const r=await fetch(base+action,{method,headers,body:data?JSON.stringify(data):undefined});
    assert.equal(r.status,code,method+' '+action);
    return r.json();
  };
  const wrapped=()=>randomBytes(60).toString('base64');
  const email='student@example.com';
  const rec={recoveryCredential:randomBytes(32).toString('hex'),keyPw:wrapped(),keyRec:wrapped()};
  const firstCredential=randomBytes(32).toString('hex');
  const first=await call('register','POST',200,{name:email,credential:firstCredential,...rec});
  assert.equal(first.recovery,true);
  assert.equal(first.keyPw,rec.keyPw);
  const login=await call('login','POST',200,{name:email,credential:firstCredential});
  assert.equal(login.keyPw,rec.keyPw);
  await call('login','POST',401,{name:email,credential:randomBytes(32).toString('hex')});
  await call('recovery/key','POST',403,{name:email,recoveryCredential:randomBytes(32).toString('hex')});
  const key=await call('recovery/key','POST',200,{name:email,recoveryCredential:rec.recoveryCredential});
  assert.equal(key.keyRec,rec.keyRec);
  const newCredential=randomBytes(32).toString('hex');
  const newKeyPw=wrapped();
  const reset=await call('recovery/complete','POST',200,{
    name:email,recoveryCredential:rec.recoveryCredential,
    newCredential,newKeyPw,
  });
  assert.equal(reset.keyPw,newKeyPw);
  assert.equal(reset.recovery,true);
  await call('me','GET',401,null,first.token);
  await call('login','POST',401,{name:email,credential:firstCredential});
  const after=await call('login','POST',200,{name:email,credential:newCredential});
  assert.equal(after.keyPw,newKeyPw);

  const legacyCredential=randomBytes(32).toString('hex');
  const legacy=await call('register','POST',200,{name:'legacy_user',credential:legacyCredential});
  assert.equal(legacy.recovery,false);
  const setup={recoveryCredential:randomBytes(32).toString('hex'),keyRec:wrapped()};
  await call('recovery/setup','POST',200,setup,legacy.token);
  const legacyKey=await call('recovery/key','POST',200,{name:'legacy_user',recoveryCredential:setup.recoveryCredential});
  assert.equal(legacyKey.keyRec,setup.keyRec);
});
