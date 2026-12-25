# Phone tester

Runs a Flutter app on several virtual phones in one browser page, on a simulated
Wi-Fi network. No Android Studio, Android SDK, emulator or real phone.

The app's own Dart code runs unchanged. A copy of it is compiled for the web with
`dart:io` and the network plugins swapped for simulated ones.

## Use it

Build and open it (needs only the Flutter SDK):

    dart tester/build.dart --app .gemini/antigravity-ide/scratch/room_manager --name Mysic
    dart tester/serve.dart

Or let GitHub build it: `.github/workflows/phone-tester.yml` builds the page on every
push and, once GitHub Pages is turned on (Settings > Pages > Source: GitHub Actions),
publishes `main` as a link that opens on any computer.

On the page you can:

- run up to four phones side by side, each with its own storage and IP address
- turn a phone's Wi-Fi off, or move it to another network
- make the signal slow or flaky
- stop phones from reaching each other, as many public networks do
- restart an app, press Android's Back button, and read each phone's `print` output

## What is simulated

| Part | Covered |
| --- | --- |
| `dart:io` | `HttpServer`, `HttpClient`, `WebSocket`, `Socket`, `ServerSocket`, `NetworkInterface`, `InternetAddress`, `File`, `Directory`, `Platform` (reports Android) |
| Plugins | `bonsoir`, `file_picker` v8, `path_provider`, `just_audio` |

Anything else in `dart:io` throws an error that says it is not available here. That
includes UDP (`RawDatagramSocket`), HTTPS servers, `RandomAccessFile` and
`FileStat`. `HttpClient` reaches the other virtual phones, not the internet. Plugins with
their own web version work as they do in any Flutter web app; the rest fail when called.

Failures carry the error codes a phone gives. Some waits are shorter than in real life, so
that you do not have to sit through them (`DEFAULT_TIMERS` in `lan/hub.js`):

| Event | Here | Real phone |
| --- | --- | --- |
| Unanswered data gives up on a connection | 60 s | about 15 min |
| Connecting to an address on another network gives up | 30 s | about 2 min |
| A phone that vanished drops out of discovery | 120 s | 120 s |

## What still needs a real phone

Permission prompts, background and screen-off behaviour, radio range, hotspots, discovery
quirks of particular phones and routers, and how tightly two speakers play together.

## Add another app

Flutter: point `--app` at it. For a plugin that needs replacing, add
`flutter/shims/<plugin>.dart` with a `register()` function, and its name to `plugins` in
`build.dart`.

React Native: not built yet. The network (`lan/hub.js`, `lan/device.js`) and the page know
nothing about Flutter. An app exported with React Native Web can join by loading
`lan/device.js` and calling `VLAN` where it would call its native network modules.

## Tests

    node --test tester/test/hub.test.js
    node tester/test/e2e.js http://localhost:8080/     # needs Playwright and a running serve.dart
