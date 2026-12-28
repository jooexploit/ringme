<div align="center">

<img src="docs/assets/logo.png" width="140" alt="Ringme logo" />

# رنة · Ringme

**خلي الـ AI agent بتاعك يرن على موبايلك.**
**Let your AI agent ring your phone.**

[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)
![Platform](https://img.shields.io/badge/Android-Flutter-02569B)
![Relay](https://img.shields.io/badge/Relay-Cloudflare%20Workers-F38020)

</div>

---

## إيه هي رنة؟ · What is Ringme?

رنة تطبيق موبايل خفيف بيدي أي AI agent طريقة يرن بيها على صاحب الموبايل
لما يحتاج قراره أو رده بسرعة: الوكيل يبعت طلب HTTP واحد، الموبايل يرن
بشاشة مكالمة كاملة، الرسالة تتقال بصوت على الموبايل، وصاحبه يرد بضغطة
(رد سريع)، أو كتابة، أو بصوته — والرد يرجع للوكيل في نفس الطلب.

Ringme is a lightweight phone app that lets any AI agent ring its owner
when it needs a decision or a quick reply: the agent sends one HTTP
request, the phone rings with a full-screen call, the message is spoken
aloud on the device, and the owner replies with a tap (quick reply),
typed text, or their voice — the reply returns in the same HTTP response.

<p align="center">
  <img src="docs/assets/onboarding.jpg" width="240" alt="Onboarding" />
  <img src="docs/assets/home.png" width="240" alt="Home" />
  <img src="docs/assets/call-ui.png" width="240" alt="Incoming call" />
</p>

## المزايا · Features

- 📞 مكالمة بملء الشاشة فوق شاشة القفل، نغمة واهتزاز، حتى والتطبيق مقفول
  (خدمة خلفية دائمة بإعادة اتصال تلقائية، وبتشتغل بعد إعادة تشغيل الموبايل).
- 🗣️ رسالة الوكيل تتقال بصوت **محلي على الموبايل** (عربي + إنجليزي،
  موديلات خفيفة بتنزل مرة واحدة، من غير نت بعدها).
- 🎙️ الرد بصوتك يتحول لكتابة على الموبايل (عربي/إنجليزي)، ويتعرض عليك
  تأكده أو تعدّله قبل الإرسال — وكتابة يدوية بديل دائم.
- 🔑 توكن خاص بيك بيتعمل من التطبيق ويتسجل عند الـ relay بتاعك.
- 📋 برومبت جاهز جوه التطبيق تنسخه وتديه لأي AI agent.
- 🔕 زرار كبير: سامح للذكاء الاصطناعي يرن عليا / لا.
- 👥 قائمة بالوكلاء اللي رنوا عليك وآخر مكالمة من كل واحد.
- 🏠 **استضافة ذاتية بالكامل**: الـ relay بتاعك على حساب Cloudflare
  بتاعك مجانًا. مفيش سيرفر مركزي ومفيش بيانات بتعدي على حد تاني.

- 📞 Full-screen incoming call over the lock screen, ringtone + vibration,
  even when the app is closed (persistent foreground service with
  auto-reconnect, restarts after reboot).
- 🗣️ The agent's message is spoken by an **on-device** voice
  (Arabic + English, light models downloaded once, then fully offline).
- 🎙️ Reply by voice, transcribed on-device (Arabic/English), shown for
  confirmation/editing before sending — typing is always available.
- 🔑 Your own token, created in the app and registered on your relay.
- 📋 A ready-made prompt inside the app to copy to any AI agent.
- 🔕 One big switch: allow AI agents to ring me, or not.
- 👥 List of agents who rang you, with their last call.
- 🏠 **Fully self-hosted**: your relay runs free on your own Cloudflare
  account. No central server, nobody else sees your calls.

## ازاي بيشتغل؟ · How it works

```
AI agent ──POST /call (Bearer token)──▶ Relay (your Cloudflare Worker)
                                              │  WebSocket (always open)
                                              ▼
                                         📱 Ringme app rings
                                              │  reply (tap / text / voice)
AI agent ◀── {status, reply} ────────────────┘
```

الموبايل ما يقدرش يفتح عنوان عام ورا الـ NAT، فالتطبيق بيفتح اتصال
WebSocket طالع منه للـ relay ويفضل مفتوح. الوكيل يبعت طلب HTTP بالتوكن،
الـ relay يوصّله للموبايل فورًا ويستنى الرد ويرجّعه في نفس الطلب.

A phone can't expose a public address behind NAT, so the app keeps an
outbound WebSocket open to the relay. The agent POSTs with the token,
the relay forwards it to the phone instantly, waits for the reply, and
returns it in the same HTTP response.

## البداية السريعة · Quick start

### ١) انشر الـ relay بتاعك على Cloudflare (مجانًا) · Deploy your relay

محتاج حساب Cloudflare مجاني. أسهل طريقة من جهازك:

You need a free Cloudflare account. Easiest from your computer:

```bash
git clone https://github.com/<owner>/ringme.git
cd ringme/relay
npx wrangler login     # مرة واحدة · one time
npx wrangler deploy    # أو: ./deploy.sh
```

هيطلعلك عنوان زي `https://ringme-relay.<your-subdomain>.workers.dev` —
ده الـ relay بتاعك. أو من لوحة Cloudflare: Workers & Pages ← Create ←
الصق كود `relay/worker.js` وانشر، وفعّل Durable Object باسم `RING_ROOM`
كلاس `RingRoom` (الـ `wrangler.toml` الجاهز بيعمل ده لوحده مع أمر النشر).

You'll get a URL like `https://ringme-relay.<your-subdomain>.workers.dev`
— that's your relay. Alternatively paste `relay/worker.js` in the
Cloudflare dashboard (Workers & Pages → Create) and bind a Durable
Object `RING_ROOM` / class `RingRoom`; the included `wrangler.toml`
does this automatically with the CLI deploy above.

> ملحوظة: مفيش relay عام جاهز — كل مستخدم بينشر بتاعه، فمكالماتك
> وتوكنك عندك انت بس.
> Note: there is no shared public relay — everyone deploys their own,
> so your calls and token stay with you only.

### ٢) نزّل التطبيق · Get the app

- من صفحة **Releases** في الريبو نزّل أحدث `ringme-*.apk` وثبّته
  (أندرويد، تثبيت مباشر).
- أو ابنيه بنفسك: `cd app && flutter build apk --release`

- Download the latest `ringme-*.apk` from the repo **Releases** page
  and install it (Android sideload).
- Or build it yourself: `cd app && flutter build apk --release`

### ٣) اربط وجرّب · Connect and test

1. افتح التطبيق وامشي خطوات الإعداد: الصلاحيات (كل واحدة بزر «فعّل»)،
   تنزيل موديلات الصوت أو تخطيها.
2. في خطوة الربط الصق عنوان الـ relay بتاعك بصيغة
   `wss://ringme-relay.<your-subdomain>.workers.dev` ودوس «اعملّي توكن».
3. انسخ البرومبت الجاهز من التطبيق واديه لأي AI agent — أو جرّب بنفسك:

1. Open the app and walk the setup steps: permissions (one "enable"
   button each), download the voice models or skip them.
2. In the connect step paste your relay URL as
   `wss://ringme-relay.<your-subdomain>.workers.dev` and tap
   "Create my token".
3. Copy the ready-made prompt from the app and give it to any AI
   agent — or test it yourself:

```bash
curl -X POST https://ringme-relay.<your-subdomain>.workers.dev/call \
  -H "Authorization: Bearer <YOUR_TOKEN>" \
  -H "Content-Type: application/json" \
  -H "User-Agent: MyAgent/1.0" \
  -d '{"agent_name":"MyAgent","reason":"Test","message":"Hello! This is a test ring.","urgency":"normal","quick_replies":["OK","Later"]}'
```

الموبايل هيرن، وردك هيرجع في رد الـ curl. 📞
Your phone rings, and your reply comes back in the curl response. 📞

## الـ API · API

| Endpoint | الوصف · Description |
|---|---|
| `POST /register` | يعمل توكن جديد ويسجّله (rate-limited) · Create + register a token |
| `POST /call` | يرن على الموبايل ويستنى الرد · Ring the phone, wait for reply |
| `GET /ws?token=…` | اتصال التطبيق الدائم · The app's persistent WebSocket |
| `GET /health` | حالة الـ relay · Relay status |
| `GET /` | محاكي موبايل في المتصفح للتجربة · Browser phone simulator |

جسم `/call` · `/call` body:

```json
{
  "agent_name": "اسم الوكيل · agent name",
  "reason": "سبب المكالمة باختصار · short reason",
  "message": "الرسالة اللي هتتقال بصوت · spoken message (ar/en)",
  "urgency": "normal | high",
  "quick_replies": ["تمام كمّل", "استنى", "بعدين"]
}
```

الرد · Response: `{"status": "accepted|rejected|snoozed|no_answer", "reply": "…"}`
— ولو الموبايل مش متصل أو الرنين موقوف: `503 no phone connected`،
وتوكن غلط: `401`. لازم `User-Agent` مخصص (الافتراضي بيترفض من Cloudflare).

## الأمان · Security

- التوكن هو مفتاح الرنين: اللي معاه يقدر يرن عليك. ما تشاركهوش غير
  مع الوكلاء اللي واثق فيهم، والبرومبت الجاهز بيحذّر من ده.
- الـ relay بيحفظ **hash** التوكن بس (SHA-256)، مش التوكن نفسه،
  وكل توكن ليه غرفة Durable Object خاصة بيه.
- الصوت (نطق وتحويل لكتابة) بيحصل على الموبايل نفسه؛ صوتك مش بيتبعت
  لأي خدمة.
- `/register` مفتوح عشان أي مستخدم جديد يبدأ فورًا، ومحمي بـ rate
  limit لكل IP. بما إن الـ relay بتاعك انت، تقدر تقفله أو تحميه زي
  ما تحب.
- شوف [SECURITY.md](SECURITY.md) للإبلاغ عن ثغرات.

- The token is the ring key: anyone holding it can ring you. Only
  share it with agents you trust; the built-in prompt warns about this.
- The relay stores only the token's **SHA-256 hash**, never the token,
  and each token gets its own Durable Object room.
- Voice (TTS + transcription) runs on the phone; your voice is never
  sent to any service.
- `/register` is open so new users can start instantly, protected by a
  per-IP rate limit. Since the relay is yours, you can lock it down
  however you like.
- See [SECURITY.md](SECURITY.md) for vulnerability reports.

## حدود معروفة · Known limitations

- لو عملت **Force Stop** للتطبيق من الإعدادات، أندرويد بيوقف كل حاجة
  لحد ما تفتحه تاني (الحل المستقبلي: FCM wake-up).
- توكن واحد لكل الوكلاء حاليًا: تقدر تديه لأكتر من وكيل واسم كل وكيل
  بيظهر في المكالمة، بس إلغاء وكيل واحد لوحده جاي في خطوة جاية
  (توكن لكل وكيل + موافقة أول مرة).
- أندرويد بس دلوقتي؛ iOS محتاج PushKit + CallKit وحساب Apple Developer.
- موديلات الصوت بتنزل مرة واحدة (~134MB نطق عربي+إنجليزي، ~103MB
  ميكروفون) ومش جوه الـ APK.

- **Force Stop** from Settings stops everything until you reopen the
  app (future fix: FCM wake-up).
- One token for all agents today: share it with several agents and
  each call shows the agent's name, but per-agent revocation is a
  future step (per-agent tokens + first-time approval).
- Android only for now; iOS needs PushKit + CallKit and an Apple
  Developer account.
- Voice models download once (~134MB Arabic+English TTS, ~103MB mic)
  and are not bundled in the APK.

## بنية المشروع · Project structure

```
ringme/
├── app/          # Flutter Android app · تطبيق أندرويد
├── relay/        # Cloudflare Worker relay (worker.js + wrangler.toml)
│   └── local/    # Node relay for local dev + browser simulator
└── docs/assets/  # logo + screenshots
```

للتطوير المحلي من غير Cloudflare: `cd relay/local && npm install && npm start`
وبعدين افتح `http://localhost:8787` لمحاكي الموبايل.
For local development without Cloudflare: `cd relay/local && npm install && npm start`,
then open `http://localhost:8787` for the phone simulator.

## المساهمة · Contributing

شوف [CONTRIBUTING.md](CONTRIBUTING.md). · See [CONTRIBUTING.md](CONTRIBUTING.md).

## الرخصة · License

[MIT](LICENSE) — استخدمه وعدّله وانشره براحتك.
[MIT](LICENSE) — use it, modify it, ship it.

## قالب البرومبت · Prompt template

البرومبت اللي جوه التطبيق قالب بمتغيرات: أول ما تدخل أو تغيّر عنوان
الـ relay والتوكن، البرومبت بيتحدث تلقائيًا بعنوانك وتوكنك في كل
مكان. القالب نفسه (`{{RELAY_URL}}` و`{{TOKEN}}` بيتبدلوا بقيمك):

The in-app prompt is a variable template: as soon as you enter or
change your relay URL and token, the prompt updates automatically
with your endpoint and token everywhere. The template itself
(`{{RELAY_URL}}` and `{{TOKEN}}` are replaced with your values):

```text
انت تقدر ترن على موبايل صاحبك عن طريق تطبيق «رنة» (Ringme) لما تحتاج قراره أو رده بسرعة.

ازاي ترن:
ابعت طلب POST على:
{{RELAY_URL}}/call

الهيدرز:
Authorization: Bearer {{TOKEN}}
Content-Type: application/json
User-Agent: <اسمك>/1.0   (لازم User-Agent مخصص، الافتراضي بيترفض)

الجسم JSON:
{
  "agent_name": "اسمك",
  "reason": "سبب المكالمة باختصار",
  "message": "الرسالة اللي هتتقال بصوت على الموبايل (عربي أو إنجليزي)",
  "urgency": "normal",
  "quick_replies": ["تمام كمّل", "استنى", "بعدين"]
}

- urgency ممكن تبقى "normal" أو "high" للحاجات المهمة بس.
- quick_replies: من 2 لـ 4 اختيارات قصيرة يقدر يرد بيها بضغطة، وهو يقدر كمان يرد بكتابة أو بصوته.
- الطلب بيستنى لحد ما يرد (لحد 60 ثانية)، والرد بيجيلك JSON فيه status:
  accepted (رد، ومعاه reply لو اختار أو كتب رد) / rejected (رفض) / snoozed (أجّل) / no_answer (ما ردش).
  لو الموبايل مش متصل أو الرنين موقوف هيرجع 503 no phone connected.

امتى ترن:
- لما تحتاج قرار أو موافقة ومش قادر تكمل من غيرها.
- لما تخلص شغل مهم أو يحصل خطأ محتاج تدخله.
- ما ترنش على حاجات تافهة أو متكررة، وما ترنش أكتر من مرة على نفس الموضوع من غير رد.

تحذير: التوكن اللي فوق ده مفتاح الرنين، ما تشاركهوش مع أي حد تاني.
```
