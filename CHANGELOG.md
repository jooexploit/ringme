# Changelog

## 1.7.0

- Token rotation and revocation: `POST /rotate` and `POST /revoke`
  (Bearer auth) on the relay, with Regenerate / Revoke buttons and
  confirmation dialogs on the app home screen. The old token gets
  `401` immediately and its phone socket is disconnected. The legacy
  `RINGME_TOKEN` Worker secret returns `403` — rotate the secret.
- `/call` field caps: `agent_name` 80, `reason` 300, `message` 1000,
  `quick_replies` max 4×80 chars; oversized requests get `400`
  (body over 16 KB gets `413`). Phone replies are capped at 1000.
- Android cleartext traffic restricted to localhost/127.0.0.1 via
  `network_security_config` (local dev relay only); real relays must
  be HTTPS/WSS.
- Pending-call metadata is persisted in the Durable Object and
  expired by alarm, so a restart during the answer wait leaves no
  stale call. (The in-flight HTTP response itself cannot survive a
  restart; the agent should retry.)
- Release signing config from `app/android/key.properties` or
  `RINGME_KEYSTORE*` env vars (gitignored), with R8 minify/shrink
  enabled. Without a keystore, APKs remain debug-signed for
  sideloading.
- Tokens are no longer printed in local relay startup logs.

## 1.6.2

- All four APK variants (arm64, arm32, x86_64, universal) with
  which-to-download guidance. English-first app and docs, Arabic
  optional. Self-hosted relay, in-app token creation and prompt.
