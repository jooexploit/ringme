# Security Policy · سياسة الأمان

## Reporting a vulnerability · الإبلاغ عن ثغرة

Please open a private security advisory on GitHub (Security → Report a
vulnerability) instead of a public issue. We'll respond as soon as we can.

افتح بلاغ أمان خاص على GitHub (Security ← Report a vulnerability) بدل
issue عام، وهنرد في أقرب وقت.

## Security model · نموذج الأمان

- Ringme is self-hosted: your relay runs on your own Cloudflare account;
  there is no central server.
- The token is the ring key. The relay stores only its SHA-256 hash;
  each token has its own Durable Object room.
- Voice processing (TTS/STT) is on-device; audio never leaves the phone.
- `/register` is open by design (rate-limited per IP) so new users can
  start instantly on their own relay; lock it down if you prefer.
- Never share your token or commit it to a repository. If it leaks,
  create a new token in the app and stop using the old one.
