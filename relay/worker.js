// Ranna (رنة) relay — Cloudflare Worker + Durable Object version.
// Same API as ../relay/server.js:
//   POST /call   Authorization: Bearer <token>, JSON body
//                {agent_name, reason, message, urgency, quick_replies}
//                Blocks until the phone answers, returns the answer JSON.
//   GET  /ws?token=<token>   WebSocket the phone app connects to.
//   POST /register  create a token (relay-generated, or app-supplied
//                {token}); stored only as SHA-256 hash in that token's
//                own Durable Object room. Rate-limited per IP.
//   POST /revoke    Authorization: Bearer <token> — invalidate it now
//                and disconnect its phone sockets. After this the
//                token gets 401 everywhere.
//   POST /rotate    Authorization: Bearer <token> — register a fresh
//                token, invalidate the old one, return the new token.
//                The legacy RINGME_TOKEN secret cannot be revoked or
//                rotated via the API (403): rotate the Worker secret
//                itself (wrangler secret put RINGME_TOKEN).
//   GET  /health
//   GET  /       web phone simulator
// Each registered token is its own room; the legacy owner secret
// (RINGME_TOKEN) keeps working in the "owner" room.
//
// The Durable Object holds the phone WebSocket(s) using the hibernation
// API, so it costs ~nothing while idle. One room ("owner") for this MVP;
// production would use one room per user with per-agent tokens.

const CALL_TIMEOUT_MS = 60000;
// Field caps for POST /call (oversized values -> 400, never truncated
// silently) and for the phone's reply (truncated, it is user input).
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

function json(code, obj) {
  return new Response(JSON.stringify(obj), {
    status: code,
    headers: { 'Content-Type': 'application/json; charset=utf-8' },
  });
}

export class RingRoom {
  constructor(ctx, env) {
    this.ctx = ctx;
    this.env = env;
    this.pending = new Map(); // call_id -> resolve fn
  }

  async fetch(request) {
    const url = new URL(request.url);

    // Internal: register this room's token hash (called by /register).
    if (url.pathname === '/_register' && request.method === 'POST') {
      const { hash } = await request.json();
      const existing = await this.ctx.storage.get('token_hash');
      if (existing) return json(409, { error: 'token already registered' });
      await this.ctx.storage.put('token_hash', hash);
      await this.ctx.storage.put('created_at', new Date().toISOString());
      return json(201, { ok: true });
    }
    // Internal: per-IP register rate limit (registry room).
    if (url.pathname === '/_rate' && request.method === 'POST') {
      const { ip } = await request.json();
      const now = Date.now();
      const key = 'rate:' + ip;
      const hits = ((await this.ctx.storage.get(key)) || []).filter(t => now - t < 3600000);
      if (hits.length >= 10) return json(429, { error: 'too many registrations, try later' });
      hits.push(now);
      await this.ctx.storage.put(key, hits);
      return json(200, { ok: true, remaining: 10 - hits.length });
    }
    // Internal: revoke this room's token (called by /revoke, /rotate).
    if (url.pathname === '/_revoke' && request.method === 'POST') {
      const registered = await this.ctx.storage.get('token_hash');
      if (!registered) return json(401, { error: 'invalid token' });
      await this.ctx.storage.delete('token_hash');
      await this.ctx.storage.delete('created_at');
      for (const [id, resolve] of this.pending) {
        resolve({ call_id: id, status: 'no_answer' });
      }
      this.pending.clear();
      const stale = await this.ctx.storage.list({ prefix: 'pending:' });
      for (const key of stale.keys()) await this.ctx.storage.delete(key);
      for (const ws of this.ctx.getWebSockets()) {
        try { ws.close(4001, 'token revoked'); } catch {}
      }
      return json(200, { ok: true, revoked: true });
    }
    // Registered-token rooms must prove registration; owner room is
    // flagged by the worker via header after secret comparison.
    if ((url.pathname === '/ws' || url.pathname === '/call' || url.pathname === '/_check') &&
        request.headers.get('X-Ringme-Owner') !== '1') {
      const registered = await this.ctx.storage.get('token_hash');
      if (!registered) return json(401, { error: 'invalid token' });
    }

    if (url.pathname === '/ws') {
      if (request.headers.get('Upgrade') !== 'websocket') {
        return json(426, { error: 'expected websocket upgrade' });
      }
      const pair = new WebSocketPair();
      const [client, server] = Object.values(pair);
      this.ctx.acceptWebSocket(server); // hibernation API
      server.send(JSON.stringify({ type: 'connected', message: 'Ranna relay connected' }));
      return new Response(null, { status: 101, webSocket: client });
    }

    if (url.pathname === '/health') {
      return json(200, { ok: true, phones_connected: this.ctx.getWebSockets().length });
    }
    if (url.pathname === '/_check') return json(200, { ok: true });

    if (url.pathname === '/call' && request.method === 'POST') {
      if (Number(request.headers.get('Content-Length') || 0) > LIMITS.body_bytes) {
        return json(413, { error: 'body too large' });
      }
      let body;
      try { body = await request.json(); }
      catch { return json(400, { error: 'body must be JSON' }); }
      const invalid = validateCall(body || {});
      if (invalid) return json(400, { error: invalid });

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

      const phones = this.ctx.getWebSockets();
      if (phones.length === 0) {
        return json(503, { error: 'no phone connected', call_id: call.call_id });
      }
      const payload = JSON.stringify(call);
      for (const ws of phones) { try { ws.send(payload); } catch {} }

      // Persist pending-call metadata so a DO restart/hibernation
      // during the wait leaves a record that expires cleanly instead
      // of a stale call. Note: the in-flight HTTP response itself
      // cannot survive a restart — the agent then sees a dropped
      // request, and the stored record is expired by alarm().
      const expires = Date.now() + CALL_TIMEOUT_MS;
      await this.ctx.storage.put('pending:' + call.call_id,
        { call_id: call.call_id, expires });
      try { await this.ctx.storage.setAlarm(expires + 1000); } catch {}
      const answer = await new Promise((resolve) => {
        const timer = setTimeout(() => {
          this.pending.delete(call.call_id);
          resolve({ call_id: call.call_id, status: 'no_answer' });
        }, CALL_TIMEOUT_MS);
        this.pending.set(call.call_id, (ans) => { clearTimeout(timer); resolve(ans); });
      });
      await this.ctx.storage.delete('pending:' + call.call_id);
      return json(200, answer);
    }

    return json(404, { error: 'not found' });
  }

  async webSocketMessage(ws, data) {
    let msg;
    try { msg = JSON.parse(data); } catch { return; }
    if (msg.type === 'call_response' && this.pending.has(msg.call_id)) {
      const resolve = this.pending.get(msg.call_id);
      this.pending.delete(msg.call_id);
      const status = ['accepted', 'rejected', 'snoozed'].includes(msg.status) ? msg.status : 'accepted';
      const reply = msg.reply ? String(msg.reply).slice(0, LIMITS.reply) : null;
      resolve({ call_id: msg.call_id, status, reply });
      const done = JSON.stringify({ type: 'call_handled', call_id: msg.call_id, status });
      for (const other of this.ctx.getWebSockets()) {
        if (other !== ws) { try { other.send(done); } catch {} }
      }
    }
  }

  // Expire persisted pending-call records (see /call). Also tells any
  // still-connected phone the call is over.
  async alarm() {
    const now = Date.now();
    const records = await this.ctx.storage.list({ prefix: 'pending:' });
    for (const [key, rec] of records) {
      if (rec && rec.expires <= now) {
        await this.ctx.storage.delete(key);
        if (!this.pending.has(rec.call_id)) {
          const done = JSON.stringify(
            { type: 'call_handled', call_id: rec.call_id, status: 'no_answer' });
          for (const ws of this.ctx.getWebSockets()) {
            try { ws.send(done); } catch {}
          }
        }
      }
    }
  }

  async webSocketClose(ws) { try { ws.close(); } catch {} }
  async webSocketError(ws) { try { ws.close(); } catch {} }
}

const SIMULATOR = `<!doctype html><html lang="ar" dir="rtl"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>رنة — محاكاة موبايل</title>
<style>body{font-family:system-ui;background:#0b1410;color:#e8f5ec;display:flex;min-height:100vh;align-items:center;justify-content:center;margin:0}
.card{background:#12241a;border:1px solid #1ED76055;border-radius:20px;padding:28px;max-width:420px;width:92%;text-align:center}
button{background:#1ED760;border:0;border-radius:999px;padding:12px 22px;font-size:16px;font-weight:700;cursor:pointer;margin:6px}
button.alt{background:#243b2e;color:#e8f5ec}input{width:90%;padding:10px;border-radius:10px;border:1px solid #35594a;background:#0b1410;color:#fff}
#ring{display:none}.pulse{font-size:64px;animation:p 1s infinite}@keyframes p{50%{transform:scale(1.15)}}</style>
<div class="card"><h1>🌵 رنة</h1><p id="st">حط التوكن واتصل عشان تستقبل مكالمات الـ agent</p>
<input id="tok" placeholder="التوكن"><br><button onclick="conn()">اتصال</button>
<div id="ring"><div class="pulse">📞</div><h2 id="who"></h2><p id="why"></p>
<button onclick="ans('accepted')">رد</button><button class="alt" onclick="ans('snoozed')">بعدين</button><button class="alt" onclick="ans('rejected')">رفض</button>
<div id="qr"></div></div></div>
<script>
let ws,call;
function conn(){const t=document.getElementById('tok').value.trim();
ws=new WebSocket('wss://'+location.host+'/ws?token='+encodeURIComponent(t));
ws.onopen=()=>st.textContent='متصل — مستني مكالمة…';
ws.onmessage=e=>{const m=JSON.parse(e.data);
if(m.type==='incoming_call'){call=m;ring.style.display='block';who.textContent=m.agent_name;why.textContent=m.reason;
try{new AudioContext().resume()}catch(_){} 
const u=new SpeechSynthesisUtterance('مكالمة من '+m.agent_name);u.lang='ar-EG';speechSynthesis.speak(u);}};}
function ans(s){ws.send(JSON.stringify({type:'call_response',call_id:call.call_id,status:s,reply:s==='accepted'?'تمام كمّل':null}));
if(s==='accepted'){const u=new SpeechSynthesisUtterance(call.message);u.lang='ar-EG';speechSynthesis.speak(u);
qr.innerHTML=call.quick_replies.map(r=>'<button class="alt" onclick="quick(\\''+r+'\\')">'+r+'</button>').join('');}
else ring.style.display='none';}
function quick(r){ws.send(JSON.stringify({type:'call_response',call_id:call.call_id,status:'accepted',reply:r}));ring.style.display='none';}
</script></html>`;

async function sha256hex(text) {
  const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text));
  return [...new Uint8Array(digest)].map(b => b.toString(16).padStart(2, '0')).join('');
}

const TOKEN_RE = /^[A-Za-z0-9_-]{32,128}$/;

export default {
  async fetch(request, env) {
    const url = new URL(request.url);

    if (url.pathname === '/' && request.method === 'GET') {
      return new Response(SIMULATOR, { headers: { 'Content-Type': 'text/html; charset=utf-8' } });
    }
    if (url.pathname === '/health') {
      const id = env.RING_ROOM.idFromName('owner');
      return env.RING_ROOM.get(id).fetch(request);
    }

    if (url.pathname === '/register' && request.method === 'POST') {
      const ip = request.headers.get('CF-Connecting-IP') || 'unknown';
      const reg = env.RING_ROOM.get(env.RING_ROOM.idFromName('registry'));
      const rate = await reg.fetch(new Request('https://do/_rate', {
        method: 'POST', body: JSON.stringify({ ip }),
      }));
      if (rate.status === 429) return rate;
      let body = {};
      try { body = await request.json(); } catch {}
      let token = typeof body.token === 'string' ? body.token.trim() : '';
      if (!token) {
        const bytes = crypto.getRandomValues(new Uint8Array(32));
        token = [...bytes].map(b => b.toString(16).padStart(2, '0')).join('');
      }
      if (!TOKEN_RE.test(token)) return json(400, { error: 'token must be 32-128 chars [A-Za-z0-9_-]' });
      if (env.RINGME_TOKEN && token === env.RINGME_TOKEN) return json(409, { error: 'token already registered' });
      const hash = await sha256hex(token);
      const room = env.RING_ROOM.get(env.RING_ROOM.idFromName('tok:' + hash));
      const res = await room.fetch(new Request('https://do/_register', {
        method: 'POST', body: JSON.stringify({ hash }),
      }));
      if (res.status !== 201) return res;
      return json(201, { ok: true, token,
        call_url: url.origin + '/call',
        ws_url: 'wss://' + url.host + '/ws' });
    }

    let presented = null;
    if (['/call', '/revoke', '/rotate'].includes(url.pathname) &&
        request.method === 'POST') {
      const auth = request.headers.get('Authorization') || '';
      presented = auth.startsWith('Bearer ') ? auth.slice(7) : null;
    } else if (url.pathname === '/ws') {
      presented = url.searchParams.get('token');
    } else {
      return json(404, { error: 'not found' });
    }
    if (!presented || !TOKEN_RE.test(presented)) return json(401, { error: 'invalid token' });

    if (env.RINGME_TOKEN && presented === env.RINGME_TOKEN) {
      if (url.pathname === '/revoke' || url.pathname === '/rotate') {
        return json(403, { error: 'legacy owner token: rotate the ' +
          'RINGME_TOKEN Worker secret instead (wrangler secret put RINGME_TOKEN)' });
      }
      const headers = new Headers(request.headers);
      headers.set('X-Ringme-Owner', '1');
      const id = env.RING_ROOM.idFromName('owner');
      return env.RING_ROOM.get(id).fetch(new Request(request, { headers }));
    }
    const hash = await sha256hex(presented);
    const room = env.RING_ROOM.get(env.RING_ROOM.idFromName('tok:' + hash));
    if (url.pathname === '/revoke') {
      return room.fetch(new Request('https://do/_revoke', { method: 'POST' }));
    }
    if (url.pathname === '/rotate') {
      const check = await room.fetch(new Request('https://do/_check'));
      if (check.status !== 200) return json(401, { error: 'invalid token' });
      const bytes = crypto.getRandomValues(new Uint8Array(32));
      const token = [...bytes].map(b => b.toString(16).padStart(2, '0')).join('');
      const newHash = await sha256hex(token);
      const newRoom = env.RING_ROOM.get(env.RING_ROOM.idFromName('tok:' + newHash));
      const reg = await newRoom.fetch(new Request('https://do/_register', {
        method: 'POST', body: JSON.stringify({ hash: newHash }),
      }));
      if (reg.status !== 201) return json(500, { error: 'rotate failed, old token kept' });
      await room.fetch(new Request('https://do/_revoke', { method: 'POST' }));
      return json(200, { ok: true, token,
        call_url: url.origin + '/call',
        ws_url: 'wss://' + url.host + '/ws' });
    }
    return room.fetch(request);
  },
};
