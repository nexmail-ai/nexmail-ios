# Security

Please report a vulnerability privately, through "Report a vulnerability" under
this repository's Security tab. Do not open a public issue for it.

## What is safe to ship in an app

Only the app key (`nxa_...`). It can register a phone, report taps and
events, and save what the app says about the person signed in. It cannot send a
push or read anything.

Keep these on your server:

- Secret API keys (`nxm_...`). The SDK refuses to start with one.
- The app's signing secret (`nxps_...`). Anyone who has it can sign in as any of
  your users and get their pushes.
