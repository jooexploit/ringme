# Contributing · المساهمة

Thanks for helping Ringme ring better! شكرًا لمساعدتك «رنة» ترن أحسن!

## Setup · الإعداد

- App: Flutter (stable) — `cd app && flutter pub get && flutter analyze`
- Relay: Node 18+ — `cd relay && npx wrangler dev` (or `relay/local` for a plain Node relay + browser simulator)

## Guidelines · إرشادات

- Keep the app light and the relay dependency-free (single `worker.js`).
- Arabic + English: user-facing strings should work in both; RTL matters.
- Never commit tokens, relay URLs of real users, keystores, or `.env` files.
- Test on a real Android phone when touching ringing, permissions, or the
  foreground service — emulators hide lock-screen/full-screen behavior.
- One change per PR, with what you tested written in the description.

- خلي التطبيق خفيف والـ relay من غير مكتبات (ملف `worker.js` واحد).
- عربي + إنجليزي: أي نص للمستخدم يشتغل بالاتنين، واتجاه RTL مهم.
- ما ترفعش توكنات أو عناوين relay حقيقية أو keystores أو ملفات `.env`.
- جرّب على موبايل أندرويد حقيقي لو لمست الرنين أو الصلاحيات أو خدمة
  الخلفية — المحاكي بيخبي سلوك شاشة القفل وملء الشاشة.
- تغيير واحد في كل PR، واكتب جرّبت إيه في الوصف.
