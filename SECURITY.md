# Security Policy

[English](SECURITY.md) · [العربية](SECURITY.ar.md)

## Reporting a vulnerability

Please open a private security advisory on GitHub (Security → Report a
vulnerability) instead of a public issue. We'll respond as soon as we
can.

## Security model

- Ringme is self-hosted: your relay runs on your own Cloudflare
  account; there is no central server.
- The token is the ring key. The relay stores only its SHA-256 hash;
  each token has its own Durable Object room.
- Voice processing (TTS/STT) is on-device; audio never leaves the
  phone.
- `/register` is open by design (rate-limited per IP) so new users can
  start instantly on their own relay; lock it down if you prefer.
- Never share your token or commit it to a repository. If it leaks,
  regenerate or revoke it from the app home screen: the old token is
  invalidated immediately (`401`) and its phone socket disconnected.
  The legacy `RINGME_TOKEN` Worker secret cannot be revoked via the
  API — rotate the secret itself.
- `/call` fields are length-capped (`agent_name` 80, `reason` 300,
  `message` 1000, `quick_replies` 4×80); oversized requests get `400`.
- The app allows cleartext traffic only to localhost (local dev
  relay); real relays must be HTTPS/WSS. Tokens are never logged.
