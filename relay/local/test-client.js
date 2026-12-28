// Automated test: acts as the phone over WebSocket, then places a call
// via POST /call and checks the answer round-trips back to the agent.
// Usage: node server.js (in another terminal) && node test-client.js
const WebSocket = require('ws');

const BASE = process.env.RELAY_URL || 'http://localhost:8787';
const TOKEN = process.env.RINGME_TOKEN || 'demo-token-change-me';

const ws = new WebSocket(`${BASE.replace('http', 'ws')}/ws?token=${TOKEN}`);
let received = null;

ws.on('open', async () => {
  console.log('[test] phone connected, placing call via POST /call ...');
  const res = await fetch(`${BASE}/call`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${TOKEN}` },
    body: JSON.stringify({
      agent_name: 'شوكي',
      reason: 'الشغل خلص',
      message: 'خلصت بناء النسخة الأولية من رنة، تحب أرن عليك تاني بعد ساعة؟',
      urgency: 'normal',
      quick_replies: ['تمام كمّل', 'بعدين'],
    }),
  });
  const answer = await res.json();
  console.log('[test] agent received answer:', JSON.stringify(answer));
  const ok = received && received.agent_name === 'شوكي'
    && answer.status === 'accepted' && answer.reply === 'تمام كمّل';
  console.log(ok ? '[test] PASS ✅' : '[test] FAIL ❌');
  ws.close();
  process.exit(ok ? 0 : 1);
});

ws.on('message', (data) => {
  const msg = JSON.parse(data.toString());
  if (msg.type === 'incoming_call') {
    received = msg;
    console.log('[test] phone ringing:', JSON.stringify(msg));
    setTimeout(() => {
      ws.send(JSON.stringify({
        type: 'call_response', call_id: msg.call_id,
        status: 'accepted', reply: 'تمام كمّل',
      }));
    }, 300);
  }
});

setTimeout(() => { console.log('[test] TIMEOUT ❌'); process.exit(1); }, 15000);
