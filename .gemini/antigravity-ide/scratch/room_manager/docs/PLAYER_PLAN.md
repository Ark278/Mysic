# Mysic synchronized player plan

Goal: every device in a room plays the shared audio file in step, within
about 10 ms, with per-device −10 ms / +10 ms buttons for fine-tuning by ear.

App root: `.gemini/antigravity-ide/scratch/room_manager` (repo Ark278/Mysic).

## 1. Review of rooms and file sharing (main @ 9e18c0b, 2026-12-19)

Verified with real-socket integration tests in
`test/integration/rooms_and_files_test.dart` (host + 2 clients on loopback).

| Scenario | Result |
|---|---|
| Host + 2 clients join, all see 3 users, one host | Pass |
| Wrong room code rejected | Pass |
| Leave via LEAVE_ROOM / socket drop removes user | Pass |
| Same device reconnecting replaces stale entry | Pass |
| Host shares 2 MB file, both clients download, sha256 matches | Pass |
| Client shares file, host + other client download | Pass |
| Re-share a file everyone has → "already has" | Pass |
| Second share during a download | **Bug C** (fixed: per-transfer IDs) |
| Client → other clients custom message | **Bug D** |
| Host ends room, clients notice | **Bug B** |
| Client leave / reject in debug build | **Bug A** |
| Re-host same port immediately | **Bug E** (intermittent) |

Bugs:

- **A** `RoomService._onRoomManagerChanged` disposes the RoomManager inside its own `notifyListeners`; debug builds assert, and the dead manager stays referenced. Fix: defer dispose (`scheduleMicrotask`).
- **B** `RoomManager.endRoom` never closes client WebSockets (upgraded sockets are detached from HttpServer), so clients never see the room end. Fix: close every socket in `_clients` first.
- **C** (fixed in PR 1 with per-transfer IDs, one file server per device, streaming hash) `FileTransferService.shareFile` force-closes the previous file server, killing in-flight downloads; only one shared file per device. Also hashes by loading whole files into memory, and `fileExistsLocally` re-hashes every stored file on each share.
- **D** `RoomManager._onMessage` relays only FILE_* types; any other client message stops at the host. `RoomService` wires a single `onUnhandledMessage` callback to file transfer, so no other service can receive messages.
- **E** `endRoom` doesn't await `_server.close`, so re-binding the same port right away can fail.
- Minor: `updateHostAdvertisement` stops/starts mDNS on each member change, so the room flickers in other devices' discovery lists. The receiver's saved file path isn't exposed, so nothing can open a downloaded file by hash.

## 2. Architecture

The host device's `RoomManager` server is the authority for both the clock
and playback state. All members (the host's own UI included) talk to it.

```
host device: RoomManager server ── PlaybackHub (clock pong, playback state, relays)
                 ▲        ▲
   CLOCK_PING/PONG     PLAYER_* commands / state
                 │        │
every device:  PlaybackService ── ClockSync ── SyncPlayer(just_audio) ── DriftController
                                     │                    │
                               FileTransferService   OffsetStore (±10 ms)
                               (localPathFor(sha256))
```

### 2.1 Clock sync

- Client sends `CLOCK_PING {t0}`; host replies only to that socket with `CLOCK_PONG {t0, ts}` where `ts` is the host's monotonic clock (a `Stopwatch` anchored to epoch at server start). Never relayed.
- `rtt = t1 − t0`, `offset = ts − (t0 + t1)/2`. 10 samples on join, re-sync every 15 s with 3 samples. A sample's uncertainty is `rtt/2` plus 50 ppm of its age; the median of the 3 best counts, so good samples stay in use (up to 10 min) while the Wi-Fi is slow. Three samples in a row that contradict the kept ones mean a clock jumped, and replace them.
- The host's own PlaybackService uses offset 0 directly.
- Implemented in `lib/sync/clock_sync.dart` (pure Dart, tested).

### 2.2 Playback state (held by PlaybackHub on the host)

```
{ trackHash, fileName, durationMs,
  status: idle | preparing | playing | paused,
  anchorServerMs,   // host-clock time at which track position 0 plays
  pausedAtMs,
  ready: {userId: bool} }
```

Position while playing = `serverNow − anchorServerMs`.

### 2.3 Messages (new, all `{type, payload}` like existing ones)

| Type | From → to | Payload |
|---|---|---|
| `CLOCK_PING` / `CLOCK_PONG` | client ↔ host | `t0`, `ts` |
| `PLAYER_LOAD` | controller → hub | `trackHash` (a file already shared via FILE_METADATA) |
| `PLAYER_READY` | client → hub | `trackHash`, `ready` (file on disk + preloaded) |
| `PLAYER_PLAY` | controller → hub | `positionMs` |
| `PLAYER_PAUSE` | controller → hub | — |
| `PLAYER_SEEK` | controller → hub | `positionMs` |
| `PLAYER_STATE` | hub → all | full state above (on every change and on join) |
| `PLAYLIST_STATE` | host → all | `items`: every song's FILE_METADATA payload, in order (on every change, join and leave) |

Controller = the room's host user (`isHost`). The hub validates the sender.
On `PLAYER_PLAY` the hub waits for all ready members (max 3 s), then sets
`anchorServerMs = serverNow + lead − positionMs`, with `lead = max(500 ms, 3 × worst RTT)`, and broadcasts `PLAYER_STATE`.

### 2.4 Starting on a device

1. On `PLAYER_STATE` with a new `trackHash`: get `localPathFor(trackHash)` from FileTransferService (sender: its original file; receiver: downloaded file). If missing, wait for the download. `setFilePath` + `load()`, then send `PLAYER_READY`.
2. When `status == playing`: target local time = `toLocal(anchorServerMs + startPos + userOffsetMs − outputLatencyMs)`. Positive `userOffsetMs` = this device plays later.
   - Future: seek to `startPos`, `Timer` until target − 20 ms, spin on the stopwatch, `play()`.
   - Past (late join): seek to `serverNow − anchorServerMs − userOffsetMs + seekCost`, `play()`.
3. Learn `playStartCostMs` (play() → sound) as a moving average. On Android just_audio extrapolates its position from the moment play() is called and corrects it only when sound comes out, so the cost is measured 1.2 s after the start, not at the first movement.

### 2.5 Drift correction

Every 1 s, but not within 1.2 s of a start or seek: `err = position − (serverNow − anchor − userOffsetMs)`, median of 3 readings. Every correction can be heard, so they are kept rare:

- After a start or offset change, trim to within 8 ms. After that, act only above 25 ms.
- Up to 250 ms: `setSpeed(1 ∓ 0.02)` (0.04 above 60 ms) for `|err|/rate` ms.
- Above 250 ms: seek, aiming ahead by the measured silence a seek causes. At most one per 15 s, and the gap doubles each time until the next start; in between, nudge.

Up to 0.1.1 this seeked for anything above 60 ms without allowing for the player's start delay, so on phones with a longer delay it missed and seeked again every 3 s (the "glitchy playback" bug). `test/player/smooth_playback_test.dart` covers it with a simulated Android player.

Implemented in `lib/sync/drift_controller.dart`.

### 2.6 ±10 ms buttons

`OffsetStore` (persisted with shared_preferences, per output route) and `OffsetControls` widget: −10 ms, label, +10 ms, reset. A change applies live through the drift controller. Local only.

### 2.7 Playlist

`PlaylistService` runs on every device; the host's copy is the only one that is edited.

- Every FILE_METADATA the host sees (its own shares included) is added at the end. A song is identified by its sha256 and is in the list at most once.
- After every change the host sends the whole list, so there is nothing to merge and copies cannot drift apart. The current song is `PLAYER_STATE.trackHash`.
- Only the host can play, skip, reorder and remove.
- When `anchorServerMs + durationMs` has passed (plus 400 ms for phones with a positive offset), the hub loads the next song and plays it like a normal PLAY. After the last one the room is paused at the end.
- The list carries each song's download address. A device that joins late downloads what it is missing, the current song first. If the sharer has left, the host offers its own copy.

## 3. Work breakdown

| # | Task | Depends on |
|---|---|---|
| 1 | Fix bugs A, B, D, E; add a message dispatcher so several services can subscribe; relay `PLAYER_*`/custom types; expose `localPathFor(sha256)` with a hash→path index (also fixes the re-hash cost in C) | — |
| 2 | Port sync engine (clock sync, drift controller, offset store + widget, 32 tests) from the earlier prototype repo; add `just_audio`, `shared_preferences` | — |
| 3 | PlaybackHub (host) + PlaybackService (every device) implementing 2.1–2.5, with loopback integration tests | 1, 2 |
| 4 | Player screen in RoomScreen: track name, play/pause, seek bar, ±10 ms controls, per-member ready state | 3 |
| 5 | Bug C (several shared files at once, streaming hash) | done |
| 6 | On-device check: 2–4 phones, record with one mic, measure offset | 4 (needs your devices) |

## 4. Acceptance

- Two Android phones on the same Wi-Fi start within 20 ms before tuning and stay within 15 ms over a 4-minute song.
- After ±10 ms tuning, no audible echo between phone speakers.
- A device that joins mid-song is in sync within 2 s.
- Pause, resume and seek keep everyone together.
