// Ranna (رنة) relay — MVP
// Lets any AI agent ring its owner's phone.
//
// Flow:
//   1. The phone app (or the web simulator at /) opens a WebSocket to /ws
//      and stays connected (outbound connection, so NAT is not a problem).
//   2. An agent sends POST /call with a bearer token and a JSON body:
//        { "agent_name": "شوكي", "reason": "...", "message": "...",
//          "urgency": "normal" | "high" | "low",
//          "quick_replies": ["تمام", "بعدين"] }        (quick_replies optional)
//   3. The relay pushes an "incoming_call" event to every connected phone.
//   4. The first phone to answer replies over the socket:
//        { "type": "call_response", "call_id": "...",
//          "status": "accepted" | "rejected" | "snoozed", "reply": "تمام كمّل" }
//   5. POST /call blocks until that answer arrives (or CALL_TIMEOUT_MS
//      passes) and returns it as JSON to the agent.
//
// Notes:
//   - Env RINGME_TOKEN is the legacy owner token. POST /register creates
//     extra tokens; POST /revoke and /rotate (Bearer auth) invalidate /
//     replace a registered token. The env token itself cannot be
//     revoked via the API — change the env value and restart.
//   - Field caps match relay/worker.js. Tokens are never logged.
//   - In production this relay moves to Cloudflare Workers + Durable
//     Objects (one object per user holding the phone socket) + FCM/APNs
//     push to wake a killed app. See ../README.md.

const http = require('http');
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const { WebSocketServer } = require('ws');

const PORT = process.env.PORT || 8787;
const TOKEN = process.env.RINGME_TOKEN || 'demo-token-change-me';
const CALL_TIMEOUT_MS = Number(process.env.CALL_TIMEOUT_MS || 60000);

const phones = new Set(); // connected phone sockets
const pending = new Map(); // call_id -> { resolve, timer, call }
const registered = new Set(); // tokens created via /register
const LIMITS = { agent_name: 80, reason: 300, message: 1000,
  quick_replies: 4, quick_reply: 80, reply: 1000, body_bytes: 16384 };

function validateCall(body) {
  for (const field of ['agent_name', 'reason', 'message']) {
    if (body[field] != null && String(body[field]).length > LIMITS[field]) {
      return `${field} exceeds ${LIMITS[field]} characters`;
    }
  }
  if (body.quick_replies != null) {
    if (!Array.isArray(body.quick_replies)) return 'quick_replies must be an array';
    if (body.quick_replies.length > LIMITS.quick_replies) {
      return `quick_replies exceeds ${LIMITS.quick_replies} items`;
    }
    if (body.quick_replies.some(r => String(r).length > LIMITS.quick_reply)) {
      return `quick_replies item exceeds ${LIMITS.quick_reply} characters`;
    }
  }
  return null;
}
function bearer(req) {
  const h = req.headers.authorization || '';
  return h.startsWith('Bearer ') ? h.slice(7) : null;
}
function tokenValid(t) { return t === TOKEN || registered.has(t); }
function disconnectPhones() {
  for (const ws of phones) { try { ws.close(4001, 'token revoked'); } catch {} }
}

function sendJson(res, code, obj) {
  const body = JSON.stringify(obj);
  res.writeHead(code, { 'Content-Type': 'application/json; charset=utf-8' });
  res.end(body);
}

function authorized(req) { return tokenValid(bearer(req)); }

const server = http.createServer((req, res) => {
  const url = new URL(req.url, `http://${req.headers.host}`);

  if (req.method === 'GET' && url.pathname === '/health') {
    return sendJson(res, 200, { ok: true, phones_connected: phones.size });
  }

  if (req.method === 'GET' && url.pathname === '/') {
    const file = path.join(__dirname, 'public', 'index.html');
    fs.readFile(file, (err, data) => {
      if (err) return sendJson(res, 500, { error: 'simulator page missing' });
      res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
      res.end(data);
    });
    return;
  }

  if (req.method === 'POST' && url.pathname === '/register') {
    let raw = '';
    req.on('data', (c) => { raw += c; if (raw.length > LIMITS.body_bytes) req.destroy(); });
    req.on('end', () => {
      let body = {};
      try { body = JSON.parse(raw || '{}'); } catch {}
      let token = typeof body.token === 'string' ? body.token.trim() : '';
      if (!token) token = crypto.randomBytes(32).toString('hex');
      if (!/^[A-Za-z0-9_-]{32,128}$/.test(token)) {
        return sendJson(res, 400, { error: 'token must be 32-128 chars [A-Za-z0-9_-]' });
      }
      if (tokenValid(token)) return sendJson(res, 409, { error: 'token already registered' });
      registered.add(token);
      sendJson(res, 201, { ok: true, token });
    });
    return;
  }

  if (req.method === 'POST' &&
      (url.pathname === '/revoke' || url.pathname === '/rotate')) {
    const presented = bearer(req);
    if (!tokenValid(presented)) return sendJson(res, 401, { error: 'invalid token' });
    if (presented === TOKEN) {
      return sendJson(res, 403, { error: 'legacy owner token: change ' +
        'RINGME_TOKEN and restart the relay instead' });
    }
    registered.delete(presented);
    disconnectPhones();
    if (url.pathname === '/revoke') return sendJson(res, 200, { ok: true, revoked: true });
    const token = crypto.randomBytes(32).toString('hex');
    registered.add(token);
    return sendJson(res, 200, { ok: true, token });
  }

  if (req.method === 'POST' && url.pathname === '/call') {
    if (!authorized(req)) return sendJson(res, 401, { error: 'invalid token' });
    let raw = '';
    req.on('data', (chunk) => { raw += chunk; if (raw.length > LIMITS.body_bytes) req.destroy(); });
    req.on('end', () => {
      let body;
      try { body = JSON.parse(raw || '{}'); }
      catch { return sendJson(res, 400, { error: 'body must be JSON' }); }
      const invalid = validateCall(body || {});
      if (invalid) return sendJson(res, 400, { error: invalid });

      const call = {
        type: 'incoming_call',
        call_id: crypto.randomUUID(),
        agent_name: String(body.agent_name || 'AI Agent'),
        reason: String(body.reason || ''),
        message: String(body.message || ''),
        urgency: ['low', 'normal', 'high'].includes(body.urgency) ? body.urgency : 'normal',
        quick_replies: Array.isArray(body.quick_replies)
          ? body.quick_replies.map(String).slice(0, 4)
          : ['تمام', 'بعدين', 'ارفض'],
        created_at: new Date().toISOString(),
      };

      if (phones.size === 0) {
        return sendJson(res, 503, { error: 'no phone connected', call_id: call.call_id });
      }

      const payload = JSON.stringify(call);
      for (const ws of phones) if (ws.readyState === ws.OPEN) ws.send(payload);
      console.log(`[call] ${call.call_id} from "${call.agent_name}" -> ${phones.size} phone(s)`);

      const timer = setTimeout(() => {
        pending.delete(call.call_id);
        sendJson(res, 200, { call_id: call.call_id, status: 'no_answer' });
      }, CALL_TIMEOUT_MS);
      pending.set(call.call_id, { resolve: (answer) => { clearTimeout(timer); sendJson(res, 200, answer); }, call });
    });
    return;
  }

  sendJson(res, 404, { error: 'not found' });
});

const wss = new WebSocketServer({ noServer: true });

server.on('upgrade', (req, socket, head) => {
  const url = new URL(req.url, `http://${req.headers.host}`);
  if (url.pathname !== '/ws') { socket.destroy(); return; }
  if (!tokenValid(url.searchParams.get('token'))) {
    socket.write('HTTP/1.1 401 Unauthorized\r\n\r\n');
    socket.destroy();
    return;
  }
  wss.handleUpgrade(req, socket, head, (ws) => wss.emit('connection', ws, req));
});

wss.on('connection', (ws) => {
  phones.add(ws);
  console.log(`[phone] connected (${phones.size} total)`);
  ws.send(JSON.stringify({ type: 'connected', message: 'Ranna relay connected' }));

  ws.on('message', (data) => {
    let msg;
    try { msg = JSON.parse(data.toString()); } catch { return; }
    if (msg.type === 'call_response' && pending.has(msg.call_id)) {
      const { resolve } = pending.get(msg.call_id);
      pending.delete(msg.call_id);
      const status = ['accepted', 'rejected', 'snoozed'].includes(msg.status) ? msg.status : 'accepted';
      console.log(`[call] ${msg.call_id} answered: ${status}${msg.reply ? ` reply="${msg.reply}"` : ''}`);
      resolve({ call_id: msg.call_id, status, reply: msg.reply ? String(msg.reply).slice(0, LIMITS.reply) : null });
      // Tell other connected phones the call was handled.
      const done = JSON.stringify({ type: 'call_handled', call_id: msg.call_id, status });
      for (const other of phones) if (other !== ws && other.readyState === other.OPEN) other.send(done);
    }
  });

  ws.on('close', () => {
    phones.delete(ws);
    console.log(`[phone] disconnected (${phones.size} total)`);
  });
});

// Keep sockets alive through proxies/NAT.
setInterval(() => {
  for (const ws of phones) if (ws.readyState === ws.OPEN) ws.ping();
}, 30000).unref();

server.listen(PORT, () => {
  console.log(`Ranna relay listening on http://localhost:${PORT}`);
  console.log(`  simulator : http://localhost:${PORT}/`);
  console.log(`  call API  : POST http://localhost:${PORT}/call  (Authorization: Bearer <token>)`);
  console.log(`  phone WS  : ws://localhost:${PORT}/ws?token=<token>`);
});
