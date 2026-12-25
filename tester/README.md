# Phone tester

Runs a Flutter app on several virtual phones in one browser page, on a simulated
Wi-Fi network. No Android Studio, Android SDK, emulator or real phone.

The app's own Dart code runs unchanged. A copy of it is compiled for the web with
`dart:io` and the network plugins swapped for simulated ones.

## Use it

Build and open it (needs only the Flutter SDK):

    dart tester/build.dart --app .gemini/antigravity-ide/scratch/room_manager --name Mysic
    dart tester/serve.dart

Or let GitHub build it: `.github/workflows/phone-tester.yml` builds and tests the page on
every push to `main` and every pull request. Once GitHub Pages is turned on (Settings >
Pages > Source: GitHub Actions), it also publishes `main` as a link. Anyone who has the
link can open it.

On the page you can:

- run up to four phones side by side, each with its own storage and IP address
- turn a phone's Wi-Fi off, or move it to another network
- make the signal slow or flaky
- stop phones from reaching each other, as many public networks do
- press Android's Back button, restart an app (its files and settings stay), or erase its data
- read each phone's `print` output and uncaught errors

## What is simulated

| Part | Covered |
| --- | --- |
| `dart:io` | `HttpServer`, `HttpClient`, `WebSocket`, `Socket`, `ServerSocket`, `NetworkInterface`, `InternetAddress`, `File`, `Directory`, `Platform` (reports Android) |
| Plugins | `bonsoir`, `file_picker` v8, `path_provider`, `just_audio`, `shared_preferences` |

Know these limits before you trust a result:

- **Only the app's own code gets the simulated network.** Packages that do networking
  themselves, such as `http`, `dio` and `web_socket_channel`, use the browser's real network
  and do not see the other virtual phones. The build names the ones it finds.
- `HttpClient` reaches the other virtual phones, not the internet.
- Not simulated: UDP (`RawDatagramSocket`), HTTPS servers, `RandomAccessFile`, `FileStat`.
  Using one is an error, when building or when the app gets there.
- A raw `Socket` cannot talk to an `HttpServer`, nor an `HttpClient` to a raw `ServerSocket`.
- Reading slowly does not slow the sender down.
- `kIsWeb` is true. `Platform` and `defaultTargetPlatform` report Android.
- Plugins with a web version of their own use it, and anything they store in the browser is
  shared by all the phones. Plugins without one fail when called.
- The mouse acts as a finger: drag to scroll. Hover effects do not show.
- Keep the page in view: browsers slow down timers in hidden tabs.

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

`test/probe` is a small app that checks the simulated `dart:io` against the real one. Its
checks must pass in both; the top of `lib/checks.dart` says how to run them.
