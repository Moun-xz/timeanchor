// TimeAnchor only. Use behind the existing HTTPS Caddy site, never bind to a public interface.
import { createServer } from 'node:http';
import { DatabaseSync } from 'node:sqlite';
import { randomBytes, createHash, scrypt, timingSafeEqual } from 'node:crypto';
import { promisify } from 'node:util';
import { pathToFileURL } from 'node:url';

const derive = promisify(scrypt);
const hash = (credential,salt) => derive(credential,salt,32,{N:32768,r:8,p:3,maxmem:64*1024*1024});
const digest = value => createHash('sha256').update(value).digest('hex');
const random = () => randomBytes(32).toString('hex');
const fail = status => { throw Object.assign(new Error(), {status}); };
const maxBytes = 6 * 1024 * 1024;
const lifetime = 30 * 86400 * 1000;
const emailPattern = /^[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}$/;
const validName = name => typeof name === 'string' && name.length <= 254 &&
  (emailPattern.test(name) || /^[a-z0-9_]{4,32}$/.test(name));
const validCredential = value => typeof value === 'string' && /^[a-f0-9]{64}$/.test(value);
const keyBlob = value => typeof value === 'string' &&
  value.length === 80 && /^[A-Za-z0-9+/]+$/.test(value) &&
  Buffer.from(value, 'base64').length === 60;
async function body(req, mime, max) {
  if (req.headers['content-type']?.split(';')[0] !== mime) fail(415);
  const length = Number(req.headers['content-length']);
  if (!Number.isSafeInteger(length) || length < 1 || length > max) fail(413);
  let used = 0;
  const chunks = [];
  for await (const chunk of req) {
    if ((used += chunk.length) > length) fail(413);
    chunks.push(chunk);
  }
  if (used !== length) fail(400);
  return Buffer.concat(chunks);
}

export function service(file) {
  const db = new DatabaseSync(file);
  db.exec('PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON; PRAGMA busy_timeout=3000; PRAGMA secure_delete=ON;');
  db.exec('CREATE TABLE IF NOT EXISTS users (id TEXT PRIMARY KEY, name TEXT UNIQUE NOT NULL, salt TEXT NOT NULL, verifier BLOB NOT NULL, created INTEGER NOT NULL, key_pw TEXT, key_rec TEXT, recovery_salt TEXT, recovery_hash BLOB);'+
    'CREATE TABLE IF NOT EXISTS sessions (token TEXT PRIMARY KEY, uid TEXT REFERENCES users(id) ON DELETE CASCADE, expires INTEGER NOT NULL);'+
    'CREATE INDEX IF NOT EXISTS sessions_uid ON sessions(uid);'+
    'CREATE TABLE IF NOT EXISTS backups (uid TEXT PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE, rev INTEGER NOT NULL, saved INTEGER NOT NULL, payload BLOB NOT NULL);');
  const columns = new Set(db.prepare('PRAGMA table_info(users)').all().map(c => c.name));
  for (const [name, type] of [['key_pw','TEXT'],['key_rec','TEXT'],['recovery_salt','TEXT'],['recovery_hash','BLOB']]) {
    if (!columns.has(name)) db.exec(`ALTER TABLE users ADD COLUMN ${name} ${type}`);
  }
  const query = text => db.prepare(text);
  const buckets = new Map();
  function limit(key, count, windowMs=60000) {
    const now = Date.now();
    let b = buckets.get(key);
    if (!b || b.end <= now) {
      if (buckets.size >= 10000) {
        for (const [k,v] of buckets) if (v.end<=now) buckets.delete(k);
        if (buckets.size>=10000) fail(429);
      }
      b = {end:now+windowMs,n:0};
      buckets.set(key,b);
    }
    if (++b.n>count) fail(429);
  }
  const metadata = id => query('SELECT rev,saved,length(payload) AS bytes FROM backups WHERE uid=?').get(id) ?? {rev:0,saved:0,bytes:0};
  const recoveryEnabled = id => !!query('SELECT key_rec FROM users WHERE id=?').get(id)?.key_rec;
  const identity = (id,name) => ({id,name,...metadata(id),recovery:recoveryEnabled(id)});
  function issueSession(id) {
    const token=random();
    query('DELETE FROM sessions WHERE expires<=?').run(Date.now());
    query('DELETE FROM sessions WHERE uid=? AND token NOT IN (SELECT token FROM sessions WHERE uid=? ORDER BY expires DESC LIMIT 4)').run(id,id);
    query('INSERT INTO sessions VALUES (?,?,?)').run(digest(token),id,Date.now()+lifetime);
    return token;
  }
  let jobs=0, uploads=0;
  const server = createServer({requestTimeout:60000,headersTimeout:10000},async (req,res)=>{
    res.setHeader('Cache-Control','no-store');
    res.setHeader('X-Content-Type-Options','nosniff');
    function send(code,value) {
      const binary = Buffer.isBuffer(value);
      res.writeHead(code, {'Content-Type':binary?'application/octet-stream':'application/json'});
      res.end(binary ? value : JSON.stringify(value));
    }
    try {
      const path=req.url, method=req.method;
      const api='/timeanchor/v1/';
      if (!path.startsWith(api)) fail(404);
      const action=path.slice(api.length);
      if (action==='health' && method==='GET') return send(200,{service:'timeanchor',version:1});
      const ip=String(req.headers['x-forwarded-for'] ?? req.socket.remoteAddress).split(',').at(-1).trim();
      limit('ip:'+ip,180);
      if (method==='POST' && (action==='register'||action==='login')) {
        const register=action==='register';
        limit('auth:'+ip,30);
        if(register) limit('signup:'+ip,15,600000);
        let input;
        try {input=JSON.parse((await body(req,'application/json',2048)).toString())} catch(e){fail(e.status??400)}
        const {name,credential,recoveryCredential,keyPw,keyRec}=input??{};
        if(!validName(name) || !validCredential(credential)) fail(400);
        let recovery=null;
        if(register && (recoveryCredential!==undefined || keyPw!==undefined || keyRec!==undefined)) {
          if(!validCredential(recoveryCredential) || !keyBlob(keyPw) || !keyBlob(keyRec)) fail(400);
          recovery={recoveryCredential,keyPw,keyRec};
        }
        limit('name:'+name,12);
        if (jobs>=3) fail(429);
        const user=query('SELECT id,salt,verifier,key_pw FROM users WHERE name=?').get(name);
        const salt=user?.salt??random();
        let check;
        jobs++;
        try {check=await hash(credential,salt)} finally {jobs--}
        let id=user?.id;
        let recoverySalt=null,recoveryHash=null;
        if(register) {
          if(user || query('SELECT 1 FROM users WHERE name=?').get(name)) fail(409);
          if(query('SELECT count(*) AS n FROM users').get().n>=10000)fail(507);
          id=random();
          if(recovery) {
            if(jobs>=3) fail(429);
            recoverySalt=random();
            jobs++;
            try {recoveryHash=await hash(recovery.recoveryCredential,recoverySalt)} finally {jobs--}
          }
          query('INSERT INTO users (id,name,salt,verifier,created,key_pw,key_rec,recovery_salt,recovery_hash) VALUES (?,?,?,?,?,?,?,?,?)')
            .run(id,name,salt,check,Date.now(),recovery?.keyPw??null,recovery?.keyRec??null,recoverySalt,recoveryHash);
        } else if(!user || !timingSafeEqual(check,user.verifier) ||
                  !query('SELECT 1 FROM users WHERE id=?').get(id)) fail(401);
        const token=issueSession(id);
        const wrappedKeyPw=register ? recovery?.keyPw : user.key_pw;
        return send(200,{...identity(id,name),token,...(wrappedKeyPw?{keyPw:wrappedKeyPw}:{})});
      }
      if (method==='POST' && (action==='recovery/key'||action==='recovery/complete')) {
        const complete=action==='recovery/complete';
        limit('recovery:'+ip,20);
        let input;
        try {input=JSON.parse((await body(req,'application/json',2048)).toString())} catch(e){fail(e.status??400)}
        const {name,recoveryCredential,newCredential,newKeyPw}=input??{};
        if(!validName(name) || !validCredential(recoveryCredential)) fail(400);
        if(complete && (!validCredential(newCredential) || !keyBlob(newKeyPw))) fail(400);
        limit('recovery-name:'+name,12);
        if(jobs>=3) fail(429);
        const user=query('SELECT id,recovery_salt,recovery_hash,key_rec FROM users WHERE name=?').get(name);
        if(!user || !user.recovery_salt || !user.recovery_hash || !user.key_rec) fail(404);
        let recoveryCheck;
        jobs++;
        try {recoveryCheck=await hash(recoveryCredential,user.recovery_salt)} finally {jobs--}
        if(!timingSafeEqual(recoveryCheck,user.recovery_hash)) fail(403);
        if(!complete) return send(200,{keyRec:user.key_rec});
        const salt=random();
        if(jobs>=3) fail(429);
        let verifier;
        jobs++;
        try {verifier=await hash(newCredential,salt)} finally {jobs--}
        query('UPDATE users SET salt=?,verifier=?,key_pw=? WHERE id=?')
          .run(salt,verifier,newKeyPw,user.id);
        query('DELETE FROM sessions WHERE uid=?').run(user.id);
        const token=issueSession(user.id);
        return send(200,{...identity(user.id,name),token,keyPw:newKeyPw});
      }
      const token=/^Bearer ([a-f0-9]{64})$/.exec(req.headers.authorization??'')?.[1];
      if (!token) fail(401);
      const session=digest(token);
      function auth(){
        const row=query('SELECT users.id,users.name FROM sessions JOIN users ON users.id=sessions.uid WHERE token=? AND expires>?').get(session,Date.now());
        if(!row) fail(401);
        return row;
      }
      const {id,name}=auth();
      if(action==='me' && method==='GET') return send(200,identity(id,name));
      if(action==='logout' && method==='POST'){
        query('DELETE FROM sessions WHERE token=?').run(session);
        return send(200,{ok:true});
      }
      if(action==='recovery/setup' && method==='POST'){
        limit('setup:'+id,6);
        let input;
        try {input=JSON.parse((await body(req,'application/json',2048)).toString())} catch(e){fail(e.status??400)}
        if(!validCredential(input?.recoveryCredential) || !keyBlob(input?.keyRec)) fail(400);
        const recoverySalt=random();
        if(jobs>=3) fail(429);
        let recoveryHash;
        jobs++;
        try {recoveryHash=await hash(input.recoveryCredential,recoverySalt)} finally {jobs--}
        auth();
        query('UPDATE users SET key_rec=?,recovery_salt=?,recovery_hash=? WHERE id=?')
          .run(input.keyRec,recoverySalt,recoveryHash,id);
        return send(200,{ok:true,recovery:true});
      }
      if(action==='backup' && method==='GET'){
        limit('read:'+id,20);
        const row=query('SELECT payload,rev FROM backups WHERE uid=?').get(id);
        if(!row)fail(404);
        res.setHeader('X-Revision',String(row.rev));
        return send(200,Buffer.from(row.payload));
      }
      if(action==='backup' && method==='PUT'){
        limit('write:'+id,10);
        if(uploads>=5) fail(429);
        uploads++;
        let payload;
        try {payload=await body(req,'application/octet-stream',maxBytes)}finally{uploads--}
        auth();
        if(payload.length<48 || payload.subarray(0,4).toString()!=='TAB1')fail(400);
        const current=metadata(id);
        if(req.headers['x-revision']!==String(current.rev))fail(409);
        const used=query('SELECT coalesce(sum(length(payload)),0) AS bytes FROM backups').get().bytes;
        if(used-current.bytes+payload.length>5*1024**3)fail(507);
        query('INSERT INTO backups VALUES(?,?,?,?) ON CONFLICT(uid) DO UPDATE SET rev=excluded.rev,saved=excluded.saved,payload=excluded.payload')
          .run(id,current.rev+1,Date.now(),payload);
        return send(200,identity(id,name));
      }
      if(action==='account' && method==='DELETE'){
        limit('delete:'+id,5);
        let input;
        try {input=JSON.parse((await body(req,'application/json',1024)).toString())}catch(e){fail(e.status??400)}
        if(typeof input?.credential!=='string' || !/^[a-f0-9]{64}$/.test(input.credential))fail(400);
        auth();
        const user=query('SELECT salt,verifier FROM users WHERE id=?').get(id);
        if(jobs>=3)fail(429);
        jobs++;
        try {if(!timingSafeEqual(await hash(input.credential,user.salt),user.verifier))fail(403)}finally{jobs--}
        auth();
        query('DELETE FROM users WHERE id=?').run(id);
        return send(200,{ok:true});
      }
      fail(404);
    } catch(e) {
      if(!res.headersSent) send(e.status??500,{error:e.status??500});
    }
  });
  server.maxConnections=100;
  server.on('close',()=>db.close());
  return server;
}
if(process.argv[1] && import.meta.url===pathToFileURL(process.argv[1]).href){
  service(process.env.TA_DATABASE || 'data/accounts.sqlite').listen(4391,'127.0.0.1');
}
