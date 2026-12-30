<p align="center">
  <img src="app/assets/icon/diallad_icon.png" alt="DialLad icon" width="112" height="112" />
</p>

<h1 align="center">DialLad</h1>

<p align="center">
  <a href="https://github.com/grimmdev/DialLad/actions/workflows/build.yml">
    <img src="https://github.com/grimmdev/DialLad/actions/workflows/build.yml/badge.svg" alt="Build Status" />
  </a>
  <a href="https://github.com/grimmdev/DialLad/releases">
    <img src="https://img.shields.io/github/v/release/grimmdev/DialLad?include_prereleases" alt="Latest Release" />
  </a>
  <a href="https://github.com/grimmdev/DialLad/releases">
    <img src="https://img.shields.io/github/downloads/grimmdev/DialLad/total?label=downloads" alt="Total Downloads" />
  </a>
  <img src="https://img.shields.io/badge/platforms-Windows%20%7C%20Android%20%7C%20Linux%20%7C%20Docker-0F766E" alt="Platforms" />
  <img src="https://img.shields.io/badge/Flutter-3.41%2B-02569B?logo=flutter&logoColor=white" alt="Flutter" />
  <a href="LICENSE">
    <img src="https://img.shields.io/badge/license-MIT-green" alt="MIT License" />
  </a>
  <a href="https://ko-fi.com/grimmdev">
    <img src="https://img.shields.io/badge/support-Ko--fi-FF5E5B" alt="Ko-fi" />
  </a>
</p>

<p align="center">
  <a href="https://glama.ai/mcp/servers/grimmdev/DialLad">
    <img src="https://glama.ai/mcp/servers/grimmdev/DialLad/badges/score.svg" alt="DialLab MCP server – quality and maintenance score on Glama" />
  </a>
</p>

<p align="center">
  <a href="https://zapstore.dev/apps/io.grimmdev.diallad"><img src="https://zapstore.dev/public/get-it-on-zapstore.svg" alt="Get it on Zapstore" height="48"></a>
  <a href="https://github.com/grimmdev/DialLad/blob/master/bucket/diallad.json"><img src="docs/badges/scoop.svg" alt="Install with Scoop" height="48"></a>
</p>

An open-source cross-platform client for Ooma Telo / Home (residential) built with Flutter and Dart. It brings your Ooma account to desktop and mobile with live calling, call history, voicemail, contacts, and account preferences.

## Install

- **All platforms (including Linux):** [GitHub Releases](https://github.com/grimmdev/DialLad/releases/latest)
- **Android (Zapstore):** [Zapstore](https://zapstore.dev/apps/io.grimmdev.diallad) (`io.grimmdev.diallad`)
- **Windows (Scoop):**
  ```powershell
  scoop bucket add diallad https://github.com/grimmdev/DialLad
  scoop install diallad
  ```

## Demo

| Desktop | Mobile |
| :---: | :---: |
| ![DialLad desktop demo](docs/demo/diallad-desktop.gif) | <img src="docs/demo/diallad-mobile.gif" alt="DialLad mobile demo" width="260" /> |

## Screenshots

| Dashboard | Dialer |
| --- | --- |
| ![Dashboard](docs/screenshots/dashboard.png) | ![Dialer](docs/screenshots/dialer.png) |

| Call Logs | Voicemail |
| --- | --- |
| ![Call Logs](docs/screenshots/calls.png) | ![Voicemail](docs/screenshots/voicemail.png) |

| Contacts | Settings |
| --- | --- |
| ![Contacts](docs/screenshots/contacts.png) | ![Settings](docs/screenshots/settings.png) |

## Features

- Sign in with your Ooma phone number and password (no API keys or extra config needed).
- Encrypted local session and app preference storage (Android Keystore AES-256-GCM on Android, DPAPI on Windows).
- Outbound and inbound SIP calling with live call timer, mute, and local `.wav` call recording.
- Two-way G.711 PCMU audio on Windows (built-in `winmm.dll`) and Android (`AudioRecord` + `AudioTrack` with speakerphone toggle), plus SRTP (`AES_CM_128_HMAC_SHA1_80`) for incoming calls.
- Automatic SIP reconnect in the background, Windows system tray support, and Android foreground service notifications.
- Merged mobile and home call logs sorted newest-first with filter chips and one-tap call back.
- Voicemail inbox with read/unread state and folder support.
- Contacts list with search and adding new contacts.
- Live Ooma settings: call forwarding, mobile calling toggles, privacy, call blocking, voicemail settings, quiet hours, and account phone numbers.
- Appearance customization with Auto, Light, and Dark modes, accent color swatches, synthesized ringtone previews, and smooth UI animations.
- Built-in update checker dialog for Windows, Linux, and Android that links directly to the latest GitHub release asset.
- Optional Model Context Protocol (MCP) support on desktop (localhost only with API key in Settings) and server/Docker (`POST /mcp`), with separate opt-in toggles for call control and preference changes.

## Project Layout

```text
DialLad/
├── app/                     # Flutter app (Windows, Android, Linux)
├── packages/
│   ├── ooma_client/         # Pure Dart SDK (REST client, SIP engine, SRTP/RTP, WAV recorder)
│   └── diallad_server/      # Headless server gateway (REST, WebSocket, signed webhooks, Docker)
└── .github/workflows/       # CI tests, desktop/mobile releases, and GHCR Docker builds
```

`packages/ooma_client` has no Flutter dependency, so it can be reused separately in CLI tools, servers, or other Dart projects.

## Getting Started

### Requirements

- Flutter SDK 3.41 or newer
- Dart SDK 3.11 or newer

### Run Tests

```bash
cd packages/ooma_client
dart pub get
dart test

cd ../diallad_server
dart pub get
dart test

cd ../../app
flutter pub get
flutter test
```

### Build Locally

Windows release binary:

```bash
cd app
flutter build windows --release
```

Android release APK:

```bash
cd app
flutter build apk --release
```

Linux release bundle:

```bash
cd app
flutter build linux --release
```

## Server (Docker)

`packages/diallad_server` runs headless as a secure REST, WebSocket, and webhook gateway. It uses separate admin credentials (`DIALLAD_ADMIN_USER` and `DIALLAD_ADMIN_PASSWORD` or `DIALLAD_ADMIN_PASSWORD_HASH`) and optional `DIALLAD_API_KEYS` to gate access, while storing the Ooma login encrypted on disk in `/data/state.enc` using `DIALLAD_ENCRYPTION_KEY`.

If no credentials are set, the server defaults to `admin` / `diallad` and prints a warning at startup. Always change the default credentials and set `DIALLAD_JWT_SECRET` (32+ characters) and `DIALLAD_ENCRYPTION_KEY` before exposing it behind a TLS reverse proxy.

```bash
docker run -d --name diallad-server -p 127.0.0.1:8080:8080 \
  -v diallad-data:/data \
  -e DIALLAD_ADMIN_USER=admin \
  -e DIALLAD_ADMIN_PASSWORD="change-me" \
  -e DIALLAD_JWT_SECRET="replace-with-32-plus-char-random-secret" \
  -e DIALLAD_ENCRYPTION_KEY="replace-with-your-encryption-key" \
  ghcr.io/grimmdev/diallad-server:latest
```

See `packages/diallad_server/.env.example` for all supported options, including CORS allowlists, signed outbound webhooks (`X-DialLad-Signature`), optional direct TLS, and MCP permissions (`DIALLAD_MCP_ALLOW_CALLS` and `DIALLAD_MCP_ALLOW_PREFS`, both `false` by default).

## MCP (AI Tools)

Both the desktop app (Windows and Linux) and the Docker server expose an MCP JSON-RPC 2.0 endpoint (`POST /mcp`) with built-in `initialize` and `tools/list` discovery:

- Desktop: enable **Local MCP Server (AI Tools)** in Settings. It binds strictly to `127.0.0.1:<port>/mcp` (default `8765`) and requires the generated API key via `X-API-Key` or `Authorization: Bearer`.
- Server/Docker: `POST /mcp` uses the same Bearer JWT or `X-API-Key` authentication as the REST API.
- Read tools (`get_status`, `list_calls`, `list_voicemails`, `list_contacts`, `add_contact`, `get_preferences`) are available when enabled. Call tools (`place_call`, `answer_call`, `decline_call`, `hang_up`, `send_dtmf`) and preference writes (`update_preferences`) stay disabled until you opt in.

## Releases and Signing

Pushing a tag starting with `v` (for example `v0.1.0`) triggers the GitHub Actions workflow in `.github/workflows/build.yml`. It runs analysis and tests, builds Windows (x64), Linux (x64), and Android (APK) artifacts, pushes the `diallad-server` Docker image to GitHub Container Registry, and publishes a GitHub Release. macOS, iOS, and Web builds are excluded from the workflow.

To sign Android release APKs in CI, add these repository secrets:

- `ANDROID_KEYSTORE_BASE64`
- `ANDROID_KEY_ALIAS`
- `ANDROID_KEY_PASSWORD`
- `ANDROID_STORE_PASSWORD`

If those secrets are not configured, CI falls back to debug signing so forks and pull requests still build.

## Notes and Limitations

- Ooma Telo / Home (residential) does not support SMS texting at the carrier level, so there is no messaging feature.
- Linux currently has no native audio backend (`AudioIO`), so calls on Linux signal without two-way audio until a PulseAudio/ALSA backend is added.
- Voicemail playback, mark-read, and delete are waiting to be verified against a live non-empty voicemail inbox.
- On Android, keeping the app alive in the background uses a foreground service and wake lock. Swiping the app closed from Recents will stop the SIP connection until you reopen it.

## Contributing

Never commit keystores, `key.properties`, APKs, `.har` captures, `.env` files, personal phone numbers, or session tokens. Most of these are already blocked in `.gitignore`.

## License

This project is licensed under the [MIT License](LICENSE).
