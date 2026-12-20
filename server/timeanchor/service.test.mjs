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
