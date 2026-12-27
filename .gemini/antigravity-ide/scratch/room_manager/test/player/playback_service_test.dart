// PlaybackService on every device (host + 2 clients, real loopback sockets,
// fake audio backends, per-device skewed clocks).
// ignore_for_file: avoid_print

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:room_manager/player/playback_state.dart';
import 'package:room_manager/services/room_service.dart';
import 'package:room_manager/sync/drift_controller.dart';
import 'package:room_manager/sync/offset_store.dart';

import 'player_test_utils.dart';

void main() {
  late PlayerHarness h;
  late PDevice host, a, b;
  List<PDevice> all() => [host, a, b];

  setUp(() async {
    h = PlayerHarness();
    await h.setUp();
    host = await h.host();
    a = await h.client('a', skew: 1234);
    b = await h.client('b', skew: -777);
    await h.waitMembers(host, 3);
    await h.synced(all());
  });

  tearDown(() => h.tearDown());

  Future<void> loadAll(List<PDevice> ds) async {
    host.svc.load(h.trackHash, fileName: 'track.mp3');
    await waitUntil(() => ds.every((d) => d.svc.isReady),
        reason: 'all ready');
    await waitUntil(() => host.hub!.state.status == PlaybackStatus.paused,
        reason: 'hub paused');
  }

  Future<void> playingEverywhere(List<PDevice> ds, {int calls = 1}) =>
      waitUntil(
        () => ds.every(
            (d) => d.backend.playing && d.backend.playCalls.length >= calls),
        reason: 'all playing',
      );

  void expectInSync(List<int> serverTimes, {int tolerance = 20}) {
    final spread = serverTimes.reduce((x, y) => x > y ? x : y) -
        serverTimes.reduce((x, y) => x < y ? x : y);
    expect(spread, lessThanOrEqualTo(tolerance), reason: '$serverTimes');
  }

  test('clock sync recovers each device\'s skew', () {
    expect(host.svc.syncedOffsetMs, 0);
    expect(a.svc.syncedOffsetMs, closeTo(-1234, 3));
    expect(b.svc.syncedOffsetMs, closeTo(777, 3));
    expect(a.svc.rttMs, isNotNull);
    expect(a.svc.clock.isSynced, isTrue);
  });

  test('LOAD -> READY -> PLAY: same anchor, play() at the same server time',
      () async {
    await loadAll(all());
    for (final d in all()) {
      expect(d.backend.path, endsWith('track.mp3'));
    }
    host.svc.play();
    await playingEverywhere(all());
    final anchor = host.hub!.state.anchorServerMs!;
    for (final d in all()) {
      expect(d.svc.state.anchorServerMs, anchor);
    }
    final times = all().map((d) => d.lastPlayServerMs()).toList();
    print('play() server times: ${times.map((t) => t - anchor).toList()}');
    expectInSync(times);
    for (final t in times) {
      expect(t - anchor, inInclusiveRange(-5, 20));
    }
  });

  test('a client that is not the host cannot control playback', () async {
    expect(host.svc.canControl, isTrue);
    expect(a.svc.canControl, isFalse);
    await loadAll(all());
    a.svc.play();
    await sleepMs(200);
    expect(host.hub!.state.isPlaying, isFalse);
    expect(a.backend.playCalls, isEmpty);
  });

  test('pause stores the position; every device pauses there', () async {
    await loadAll(all());
    host.svc.play();
    await playingEverywhere(all());
    await sleepMs(300);
    host.svc.pause();
    await waitUntil(() => all().every((d) => !d.backend.playing));
    final at = host.hub!.state.pausedAtMs;
    expect(at, inInclusiveRange(250, 400));
    await waitUntil(() => all().every((d) => d.svc.state.pausedAtMs == at));
    await sleepMs(20);
    for (final d in all()) {
      expect(d.backend.position.inMilliseconds, at);
    }

    // Resume continues from there on all devices together.
    host.svc.play();
    await playingEverywhere(all(), calls: 2);
    final anchor = host.hub!.state.anchorServerMs!;
    final times = all().map((d) => d.lastPlayServerMs()).toList();
    expectInSync(times);
    expect(times.first - anchor, closeTo(at, 20));
  });

  test('seek while playing re-anchors and restarts everyone together',
      () async {
    await loadAll(all());
    host.svc.play();
    await playingEverywhere(all());
    host.svc.seek(20000);
    await playingEverywhere(all(), calls: 2);
    final anchor = host.hub!.state.anchorServerMs!;
    final times = all().map((d) => d.lastPlayServerMs()).toList();
    expectInSync(times);
    expect(times.first - anchor, closeTo(20000, 20));
    for (final d in all()) {
      expect(d.backend.seeks.last, 20000);
    }
    await sleepMs(100);
    final pos = all().map((d) => d.backend.position.inMilliseconds).toList();
    expectInSync(pos, tolerance: 15);
  });

  test('a late joiner seeks to the room position and plays in sync',
      () async {
    await loadAll(all());
    host.svc.play();
    await playingEverywhere(all());
    await sleepMs(800);

    final c = await h.client('c', skew: 4321);
    await waitUntil(() => c.backend.playing, reason: 'late joiner playing');
    expect(c.backend.seeks.last, greaterThan(800));
    await sleepMs(50);
    final hostPos = host.backend.position.inMilliseconds;
    final cPos = c.backend.position.inMilliseconds;
    expect(cPos, closeTo(hostPos, 20));
    expect(c.svc.expectedPositionNowMs! - cPos, inInclusiveRange(-20, 20));
    expect(host.hub!.state.ready[c.userId], isTrue);
  });

  test('offset change applies live: big jumps seek, small ones nudge',
      () async {
    await loadAll(all());
    host.svc.play();
    await playingEverywhere(all());
    await sleepMs(300);

    await a.offset.set(100); // a plays 100 ms later
    await sleepMs(30);
    expect(a.svc.lastDriftAction, isA<DriftSeek>());
    expect(
      a.backend.position.inMilliseconds,
      closeTo(host.backend.position.inMilliseconds - 100, 15),
    );

    await sleepMs(60); // let the seek settle
    await a.offset.set(110); // +10 ms: left to the drift controller
    final seeks = a.backend.seeks.length;
    await sleepMs(20);
    expect(a.backend.seeks.length, seeks);
    DriftAction? action;
    for (var i = 0; i < 3; i++) {
      action = a.svc.driftTick();
    }
    expect(action, isA<DriftNudge>());
    expect((action! as DriftNudge).speed, 0.98); // ahead -> slow down
    expect((action as DriftNudge).durationMs, closeTo(500, 100));
    await sleepMs(20);
    expect(a.backend.speed, 0.98);
  });

  test('drift loop: a glitch is seeked away, slow drift is nudged', () async {
    await loadAll(all());
    host.svc.play();
    await playingEverywhere(all());
    await sleepMs(100);

    b.backend.jump(400);
    DriftAction? action;
    for (var i = 0; i < 3; i++) {
      action = b.svc.driftTick();
    }
    expect(action, isA<DriftSeek>());
    await sleepMs(10);
    expect(b.backend.position.inMilliseconds - b.svc.expectedPositionNowMs!,
        inInclusiveRange(-8, 8));

    b.backend.rate = 0.92; // runs 8% slow
    await sleepMs(500); // ~40 ms behind
    for (var i = 0; i < 3; i++) {
      action = b.svc.driftTick();
    }
    expect(action, isA<DriftNudge>());
    expect((action! as DriftNudge).speed, 1.02);
    await sleepMs(10);
    expect(b.backend.speeds.last, 1.02);
    expect(b.svc.driftTick(), isNull); // no new decision while nudging
  });

  test('periodic drift loop corrects by itself', () async {
    final c = await h.client('c',
        skew: 50, driftInterval: const Duration(milliseconds: 50));
    await c.svc.initialSync;
    await loadAll([...all(), c]);
    host.svc.play();
    await playingEverywhere([...all(), c]);
    c.backend.jump(-300);
    await waitUntil(() => c.svc.lastDriftAction is DriftSeek,
        reason: 'automatic seek');
    await sleepMs(20);
    expect(c.backend.position.inMilliseconds,
        closeTo(host.backend.position.inMilliseconds, 15));
  });

  test('learns play() start-up cost and compensates on the next start',
      () async {
    b.backend.startLatencyMs = 40;
    await loadAll(all());
    host.svc.play();
    await playingEverywhere(all());
    await waitUntil(() => b.svc.playStartCostMs > 0, reason: 'cost learned');
    expect(b.svc.playStartCostMs, closeTo(40, 3));

    host.svc.seek(10000);
    await playingEverywhere(all(), calls: 2);
    final anchor = host.hub!.state.anchorServerMs!;
    // b calls play() ~40 ms early, so its audio starts with the others.
    expect(host.lastPlayServerMs() - b.lastPlayServerMs(), closeTo(40, 15));
    await sleepMs(100);
    expect(b.backend.position.inMilliseconds,
        closeTo(host.backend.position.inMilliseconds, 15));
    expect(host.lastPlayServerMs() - anchor, closeTo(10000, 20));
  });

  test('dispose stops timers and releases the backend', () async {
    await loadAll(all());
    host.svc.play();
    await playingEverywhere(all());
    a.svc.dispose();
    await sleepMs(20);
    expect(a.backend.disposed, isTrue);
    host.svc.pause();
    await sleepMs(100);
    expect(a.backend.playing, isTrue); // no longer following the room
  });

  test('RoomService wires hub + service, real file share, disposes on end',
      () async {
    final hostBackend = FakeAudioBackend(h.base);
    final clientBackend = FakeAudioBackend(h.base);
    final port = await freePort();
    final hs = RoomService(
      audioBackendFactory: () => hostBackend,
      offsetStore: OffsetStore(persistence: MemoryPersistence()),
    );
    final cs = RoomService(
      audioBackendFactory: () => clientBackend,
      offsetStore: OffsetStore(persistence: MemoryPersistence()),
    );
    hs.fileTransferService.customStoragePath = '${h.root.path}/rs_host';
    cs.fileTransferService.customStoragePath = '${h.root.path}/rs_client';
    try {
      await hs.initHostRoomManager(
          port: port, userId: 'rs_host', userName: 'H', roomCode: roomCode);
      await cs.initClientRoomManager(
          host: '127.0.0.1',
          port: port,
          userId: 'rs_client',
          userName: 'C',
          roomCode: roomCode);
      expect(hs.playbackHub, isNotNull);
      expect(cs.playbackHub, isNull);
      expect(hs.playbackService!.hub, same(hs.playbackHub));
      await waitUntil(() => hs.roomManager!.users.length == 2);
      await cs.playbackService!.initialSync;

      final src = File('${h.root.path}/song.mp3');
      await src.writeAsBytes(h.trackBytes!);
      final meta = await hs.shareFile(src);
      hs.playbackService!.load(meta.sha256Hash, fileName: meta.fileName);
      await waitUntil(
          () => hs.playbackService!.isReady && cs.playbackService!.isReady,
          reason: 'ready after download');
      expect(clientBackend.path, isNot(src.path));
      hs.playbackService!.play();
      await waitUntil(() => hostBackend.playing && clientBackend.playing);
      expect(
        (hostBackend.playCalls.last -
                cs.playbackService!.clock.toServer(clientBackend.playCalls.last))
            .abs(),
        lessThanOrEqualTo(20),
      );

      await hs.endRoom();
      expect(hs.playbackService, isNull);
      expect(hs.playbackHub, isNull);
      await waitUntil(() => cs.playbackService == null,
          reason: 'client torn down');
      await sleepMs(20);
      expect(hostBackend.disposed, isTrue);
      expect(clientBackend.disposed, isTrue);
    } finally {
      await hs.endRoom();
      cs.disposeRoomManager();
      await hs.fileTransferService.stopSharing();
      await cs.fileTransferService.stopSharing();
    }
  });
}
