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
// MVP notes:
//   - One shared demo token (env RINGME_TOKEN, default below). Production
//     must issue one token per agent, require the owner's approval the
//     first time an agent calls, and support revoking a token from the app.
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

function sendJson(res, code, obj) {
  const body = JSON.stringify(obj);
  res.writeHead(code, { 'Content-Type': 'application/json; charset=utf-8' });
  res.end(body);
}

function authorized(req) {
  const header = req.headers.authorization || '';
  return header === `Bearer ${TOKEN}`;
}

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

  if (req.method === 'POST' && url.pathname === '/call') {
    if (!authorized(req)) return sendJson(res, 401, { error: 'invalid token' });
    let raw = '';
    req.on('data', (chunk) => { raw += chunk; if (raw.length > 65536) req.destroy(); });
    req.on('end', () => {
      let body;
      try { body = JSON.parse(raw || '{}'); }
      catch { return sendJson(res, 400, { error: 'body must be JSON' }); }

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
  if (url.searchParams.get('token') !== TOKEN) {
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
      resolve({ call_id: msg.call_id, status, reply: msg.reply || null });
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
  console.log(`  call API  : POST http://localhost:${PORT}/call  (Authorization: Bearer ${TOKEN})`);
  console.log(`  phone WS  : ws://localhost:${PORT}/ws?token=${TOKEN}`);
});
