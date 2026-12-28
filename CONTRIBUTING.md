# Contributing

[English](CONTRIBUTING.md) · [العربية](CONTRIBUTING.ar.md)

Thanks for helping Ringme ring better!

## Setup

- App: Flutter (stable) — `cd app && flutter pub get && flutter analyze`
- Relay: Node 18+ — `cd relay && npx wrangler dev` (or `relay/local`
  for a plain Node relay + browser simulator)

## Guidelines

- Keep the app light and the relay dependency-free (single `worker.js`).
- English is the primary language; Arabic is a supported translation.
  User-facing strings should work in both, and RTL matters.
- Never commit tokens, relay URLs of real users, keystores, or `.env`
  files.
- Test on a real Android phone when touching ringing, permissions, or
  the foreground service — emulators hide lock-screen/full-screen
  behavior.
- One change per PR, with what you tested written in the description.
