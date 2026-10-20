/**
 * 时光锚 · 大模型复盘代理
 *
 * 作用：把百炼（DashScope）的密钥留在服务端，客户端不需要填任何 Key。
 * 转发方式为原样透传，返回仍是标准 OpenAI SSE 格式，客户端解析逻辑不用改。
 *
 * 运行：
 *   DASHSCOPE_API_KEY=sk-xxx PORT=8787 node llm-proxy.js
 *
 * 客户端编译时注入地址：
 *   flutter build apk --dart-define=LLM_PROXY_URL=https://your-domain/v1/chat/completions
 *
 * 注意：
 * - 生产环境请放在 HTTPS 之后（nginx / 云厂商网关），不要裸奔 HTTP。
 * - 建议在网关层再加一层频率限制，这里的限流只是兜底。
 */

const http = require('http');

const UPSTREAM =
  'https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions';
const API_KEY = process.env.DASHSCOPE_API_KEY || '';
const PORT = Number(process.env.PORT || 8787);
const ALLOWED_MODELS = new Set(['qwen-turbo', 'qwen-plus']);
const MAX_BODY_BYTES = 32 * 1024;
const RATE_LIMIT_PER_MINUTE = Number(process.env.RATE_LIMIT_PER_MINUTE || 20);

if (!API_KEY) {
  console.error('缺少环境变量 DASHSCOPE_API_KEY');
  process.exit(1);
}

// 简易限流：单 IP 每分钟次数
const hits = new Map();
function allow(ip) {
  const now = Date.now();
  const win = hits.get(ip) || [];
  const recent = win.filter((t) => now - t < 60_000);
  if (recent.length >= RATE_LIMIT_PER_MINUTE) {
    hits.set(ip, recent);
    return false;
  }
  recent.push(now);
  hits.set(ip, recent);
  return true;
}

function send(res, code, obj) {
  const body = JSON.stringify(obj);
  res.writeHead(code, {
    'Content-Type': 'application/json; charset=utf-8',
    'Content-Length': Buffer.byteLength(body),
  });
  res.end(body);
}

const server = http.createServer((req, res) => {
  if (req.method === 'GET' && req.url === '/healthz') {
    return send(res, 200, { ok: true });
  }

  if (req.method !== 'POST' || !req.url.startsWith('/v1/chat/completions')) {
    return send(res, 404, { error: 'not found' });
  }

  const ip = req.socket.remoteAddress || 'unknown';
  if (!allow(ip)) {
    return send(res, 429, { error: '请求过于频繁，请稍后再试' });
  }

  let size = 0;
  const chunks = [];
  req.on('data', (c) => {
    size += c.length;
    if (size > MAX_BODY_BYTES) {
      send(res, 413, { error: '请求体过大' });
      req.destroy();
      return;
    }
    chunks.push(c);
  });

  req.on('end', async () => {
    let payload;
    try {
      payload = JSON.parse(Buffer.concat(chunks).toString('utf8'));
    } catch (_) {
      return send(res, 400, { error: '请求体不是合法 JSON' });
    }

    // 模型白名单，避免被拿来跑贵重模型
    if (!ALLOWED_MODELS.has(payload.model)) {
      return send(res, 400, { error: '不支持的模型' });
    }
    // 强制流式：客户端按 SSE 解析
    payload.stream = true;

    try {
      const upstream = await fetch(UPSTREAM, {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          Authorization: `Bearer ${API_KEY}`,
        },
        body: JSON.stringify(payload),
      });

      if (!upstream.ok) {
        const text = await upstream.text();
        return send(res, upstream.status, {
          error: '上游返回错误',
          detail: text.slice(0, 500),
        });
      }

      res.writeHead(200, {
        'Content-Type': 'text/event-stream; charset=utf-8',
        'Cache-Control': 'no-cache',
        Connection: 'keep-alive',
        'X-Accel-Buffering': 'no',
      });

      const reader = upstream.body.getReader();
      const decoder = new TextDecoder();
      while (true) {
        const { done, value } = await reader.read();
        if (done) break;
        res.write(decoder.decode(value, { stream: true }));
      }
      res.end();
    } catch (e) {
      if (!res.headersSent) {
        send(res, 502, { error: '连接上游失败', detail: String(e).slice(0, 200) });
      } else {
        res.end();
      }
    }
  });
});

server.listen(PORT, () => {
  console.log(`llm-proxy listening on :${PORT}`);
});
