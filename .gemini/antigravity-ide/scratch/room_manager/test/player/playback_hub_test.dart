// PlaybackHub over real loopback RoomManagers; clients are driven with raw
// messages (no PlaybackService) so the hub's protocol is tested on its own.
// ignore_for_file: avoid_print

import 'package:flutter_test/flutter_test.dart';
import 'package:room_manager/player/playback_state.dart';

import 'player_test_utils.dart';

List<Map<String, dynamic>> ofType(PDevice d, String type) =>
    d.received.where((m) => m['type'] == type).toList();

PlaybackState? lastState(PDevice d) {
  final s = ofType(d, PlayerMessages.state);
  return s.isEmpty
      ? null
      : PlaybackState.fromJson(
          (s.last['payload'] as Map).cast<String, dynamic>());
}

void send(PDevice d, String type, [Map<String, dynamic> payload = const {}]) =>
    d.rm.sendMessage({'type': type, 'payload': payload});

void main() {
  late PlayerHarness h;
  late PDevice host, a, b;

  setUp(() async {
    h = PlayerHarness();
    await h.setUp();
    host = await h.host(
        withService: false, readyTimeout: const Duration(milliseconds: 400));
    a = await h.client('a', withService: false);
    b = await h.client('b', withService: false);
    await h.waitMembers(host, 3);
    await waitUntil(() => a.rm.users.length == 3 && b.rm.users.length == 3);
  });

  tearDown(() => h.tearDown());

  test('PlaybackState JSON round trip', () {
    const s = PlaybackState(
      trackHash: 'abc',
      fileName: 'x.mp3',
      durationMs: 1000,
      status: PlaybackStatus.playing,
      anchorServerMs: 123456,
      pausedAtMs: 42,
      ready: {'u1': true, 'u2': false},
    );
    expect(PlaybackState.fromJson(s.toJson()), s);
    expect(PlaybackState.fromJson(const {}), PlaybackState.idle);
    expect(s.positionAt(123556), 100);
    expect(s.copyWith(clearAnchor: true).anchorServerMs, isNull);
  });

  test('CLOCK_PONG goes only to the pinging client, with hub time', () async {
    final before = host.hub!.nowMs();
    send(a, PlayerMessages.clockPing, {'id': 7, 't0': 1, 'rttMs': 4});
    await waitUntil(() => ofType(a, PlayerMessages.clockPong).isNotEmpty);
    await sleepMs(50);
    final pong = ofType(a, PlayerMessages.clockPong).single['payload'] as Map;
    expect(pong['id'], 7);
    expect(pong['t0'], 1);
    expect(pong['ts'], greaterThanOrEqualTo(before));
    expect(pong['ts'], lessThanOrEqualTo(host.hub!.nowMs()));
    expect(ofType(b, PlayerMessages.clockPong), isEmpty);
    expect(ofType(b, PlayerMessages.clockPing), isEmpty);
    expect(ofType(host, PlayerMessages.clockPing), isEmpty);
  });

  test('lead is max(500, 3 x worst reported RTT)', () async {
    expect(host.hub!.leadMs, 500);
    send(a, PlayerMessages.clockPing, {'id': 1, 't0': 0, 'rttMs': 250});
    await waitUntil(() => host.hub!.leadMs == 750);
    send(b, PlayerMessages.clockPing, {'id': 1, 't0': 0, 'rttMs': 20});
    await sleepMs(50);
    expect(host.hub!.leadMs, 750);
    a.rm.leaveRoom();
    await waitUntil(() => host.hub!.leadMs == 500, reason: 'rtt dropped');
  });

  test('non-host LOAD/PLAY/PAUSE/SEEK are rejected and not relayed', () async {
    send(a, PlayerMessages.load, {'trackHash': h.trackHash});
    send(a, PlayerMessages.play, {'positionMs': 0});
    await sleepMs(150);
    expect(host.hub!.state, PlaybackState.idle);
    expect(ofType(b, PlayerMessages.load), isEmpty);
    // b only got the idle state sent to it on join.
    expect(lastState(b), PlaybackState.idle);
    expect(host.hub!.load(a.userId, h.trackHash), isFalse);

    // The host's own commands work; then a client still cannot pause.
    expect(host.hub!.load(host.userId, h.trackHash), isTrue);
    for (final d in [host, a, b]) {
      host.hub!.ready(d.userId, h.trackHash);
    }
    expect(host.hub!.play(host.userId), isTrue);
    send(b, PlayerMessages.pause);
    send(b, PlayerMessages.state, PlaybackState.idle.toJson());
    await sleepMs(150);
    expect(host.hub!.state.status, PlaybackStatus.playing);
    expect(lastState(a)!.status, PlaybackStatus.playing);
  });

  test('LOAD -> all READY -> PLAY: same anchor broadcast to everyone',
      () async {
    host.hub!.load(host.userId, h.trackHash, fileName: 'track.mp3');
    await waitUntil(() => lastState(a)?.trackHash == h.trackHash &&
        lastState(b)?.trackHash == h.trackHash);
    final s0 = lastState(a)!;
    expect(s0.status, PlaybackStatus.preparing);
    expect(s0.ready, {host.userId: false, a.userId: false, b.userId: false});

    host.hub!.ready(host.userId, h.trackHash, durationMs: 60000);
    send(a, PlayerMessages.ready, {'trackHash': h.trackHash, 'ready': true});
    send(b, PlayerMessages.ready, {'trackHash': h.trackHash, 'ready': true});
    send(b, PlayerMessages.ready, {'trackHash': 'stale', 'ready': true});
    await waitUntil(() => host.hub!.state.status == PlaybackStatus.paused,
        reason: 'all ready -> paused');
    expect(host.hub!.state.durationMs, 60000);

    final t = host.hub!.nowMs();
    host.hub!.play(host.userId, positionMs: 1000);
    await waitUntil(() =>
        lastState(a)?.isPlaying == true && lastState(b)?.isPlaying == true);
    final anchor = host.hub!.state.anchorServerMs!;
    expect(anchor, inInclusiveRange(t + 500 - 1000, t + 520 - 1000));
    expect(lastState(a)!.anchorServerMs, anchor);
    expect(lastState(b)!.anchorServerMs, anchor);
    expect(lastState(host)!.anchorServerMs, anchor); // host-local delivery
  });

  test('PLAY waits for unready members, at most readyTimeout', () async {
    host.hub!.load(host.userId, h.trackHash);
    host.hub!.ready(host.userId, h.trackHash);
    send(a, PlayerMessages.ready, {'trackHash': h.trackHash});
    await waitUntil(() => host.hub!.state.ready[a.userId] == true);

    final sw = Stopwatch()..start();
    host.hub!.play(host.userId);
    expect(host.hub!.hasPendingPlay, isTrue);
    expect(host.hub!.state.isPlaying, isFalse);
    await waitUntil(() => host.hub!.state.isPlaying);
    expect(sw.elapsedMilliseconds, inInclusiveRange(350, 1000));

    // Second time b answers quickly: play starts as soon as it is ready.
    host.hub!.load(host.userId, '${h.trackHash}2');
    host.hub!.ready(host.userId, '${h.trackHash}2');
    send(a, PlayerMessages.ready, {'trackHash': '${h.trackHash}2'});
    await waitUntil(() => host.hub!.state.ready[a.userId] == true);
    sw.reset();
    host.hub!.play(host.userId);
    send(b, PlayerMessages.ready, {'trackHash': '${h.trackHash}2'});
    await waitUntil(() => host.hub!.state.isPlaying);
    expect(sw.elapsedMilliseconds, lessThan(300));
  });

  test('pause stores the position; seek moves it or re-anchors', () async {
    host.hub!.load(host.userId, h.trackHash);
    for (final d in [host, a, b]) {
      host.hub!.ready(d.userId, h.trackHash);
    }
    host.hub!.play(host.userId, positionMs: 0);
    final anchor = host.hub!.state.anchorServerMs!;
    await sleepMs(700); // 500 ms lead, then ~200 ms of playback
    host.hub!.pause(host.userId);
    final paused = host.hub!.state;
    expect(paused.status, PlaybackStatus.paused);
    expect(paused.anchorServerMs, isNull);
    expect(paused.pausedAtMs, closeTo(host.hub!.nowMs() - anchor, 20));
    expect(paused.pausedAtMs, inInclusiveRange(150, 400));

    host.hub!.seek(host.userId, 30000);
    expect(host.hub!.state.pausedAtMs, 30000);
    expect(host.hub!.state.status, PlaybackStatus.paused);

    host.hub!.play(host.userId); // resumes from 30000
    final a1 = host.hub!.state.anchorServerMs!;
    expect(host.hub!.nowMs() + 500 - a1, closeTo(30000, 20));
    host.hub!.seek(host.userId, 5000);
    final a2 = host.hub!.state.anchorServerMs!;
    expect(host.hub!.nowMs() + 500 - a2, closeTo(5000, 20));
    expect(host.hub!.state.isPlaying, isTrue);
    await waitUntil(() => lastState(b)?.anchorServerMs == a2);

    host.hub!.seek(host.userId, -50);
    expect(host.hub!.state.pausedAtMs, 0);
  });

  test('members who leave are dropped from ready; joiners get the state',
      () async {
    host.hub!.load(host.userId, h.trackHash);
    host.hub!.ready(host.userId, h.trackHash);
    send(a, PlayerMessages.ready, {'trackHash': h.trackHash});
    await waitUntil(() => host.hub!.state.ready[a.userId] == true);

    b.rm.leaveRoom();
    await waitUntil(() => !host.hub!.state.ready.containsKey(b.userId),
        reason: 'b dropped');
    expect(host.hub!.state.status, PlaybackStatus.preparing);
    await waitUntil(() => lastState(a)!.ready.length == 2);

    final c = await h.client('c', withService: false);
    await waitUntil(() => lastState(c)?.trackHash == h.trackHash,
        reason: 'joiner got state');
    expect(lastState(c)!.ready[c.userId], isFalse);
    expect(host.hub!.state.ready.keys,
        unorderedEquals([host.userId, a.userId, c.userId]));
  });
}
