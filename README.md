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
  <img src="https://img.shields.io/badge/platforms-Windows%20%7C%20Android%20%7C%20Linux%20%7C%20Web-0F766E" alt="Platforms" />
  <img src="https://img.shields.io/badge/Flutter-3.41%2B-02569B?logo=flutter&logoColor=white" alt="Flutter" />
  <a href="LICENSE">
    <img src="https://img.shields.io/badge/license-MIT-green" alt="MIT License" />
  </a>
</p>

An open-source cross-platform client for Ooma Telo / Home (residential) built with Flutter and Dart. It brings your Ooma account to desktop and mobile with live calling, call history, voicemail, contacts, and account preferences.

## Features

- Sign in with your Ooma phone number and password (no API keys or extra config needed).
- Encrypted local session and app preference storage (Android Keystore AES-256-GCM on Android, DPAPI on Windows).
- Outbound and inbound SIP calling with live call timer, mute, and local `.wav` call recording.
- Two-way G.711 PCMU audio on Windows (built-in `winmm.dll`), plus Android `AudioTrack` playback, foreground service, and incoming call notifications.
- Merged mobile and home call logs sorted newest-first with filter chips and one-tap call back.
- Voicemail inbox with read/unread state and folder support.
- Contacts list with search and adding new contacts.
- Live Ooma settings: call forwarding, mobile calling toggles, privacy, call blocking, voicemail settings, quiet hours, and account phone numbers.
- Appearance customization with Auto, Light, and Dark modes, accent color swatches, and synthesized ringtone previews.

## Project Layout

```text
DialLad/
├── app/                     # Flutter app (Windows, Android, Linux, Web)
├── packages/
│   └── ooma_client/         # Pure Dart SDK (REST client, SIP engine, RTP, WAV recorder)
└── .github/workflows/       # CI tests and multi-platform release builds
```

`packages/ooma_client` has no Flutter dependency, so it can be reused separately in CLI tools or other Dart projects.

## Getting Started

### Requirements

- Flutter SDK 3.41 or newer
- Dart SDK 3.11 or newer

### Run Tests

```bash
cd packages/ooma_client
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

Web release build:

```bash
cd app
flutter build web --release
```

## Releases and Signing

Pushing a tag starting with `v` (for example `v0.1.0`) triggers the GitHub Actions workflow in `.github/workflows/build.yml`. It runs analysis and tests, builds Windows (x64), Linux (x64), Android (APK), and Web artifacts, and publishes a GitHub Release. macOS and iOS are excluded from the workflow.

To sign Android release APKs in CI, add these repository secrets:

- `ANDROID_KEYSTORE_BASE64`
- `ANDROID_KEY_ALIAS`
- `ANDROID_KEY_PASSWORD`
- `ANDROID_STORE_PASSWORD`

If those secrets are not configured, CI falls back to debug signing so forks and pull requests still build.

## Notes and Limitations

- Ooma Telo / Home (residential) does not support SMS texting at the carrier level, so there is no messaging feature.
- Android two-way microphone capture (`AudioRecord`) is not yet wired into the native bridge; Android currently supports speaker playback, ringtone previews, background notifications, and all REST features.
- On Android, keeping the app alive in the background uses a foreground service and wake lock. Swiping the app closed from Recents will stop the SIP connection until you reopen it.

## Contributing

Never commit keystores, `key.properties`, APKs, `.har` captures, `.env` files, personal phone numbers, or session tokens. Most of these are already blocked in `.gitignore`.

## License

This project is licensed under the [MIT License](LICENSE).
