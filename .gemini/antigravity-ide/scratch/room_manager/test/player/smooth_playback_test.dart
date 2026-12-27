// A minute or more of playback on two simulated Android phones: sync
// corrections must not be audible as repeated dropouts.
import 'dart:math';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:room_manager/models/room_user.dart';
import 'package:room_manager/player/playback_hub.dart';
import 'package:room_manager/player/playback_service.dart';
import 'package:room_manager/sync/offset_store.dart';

import 'android_audio_sim.dart';
import 'player_test_utils.dart' show MemoryPersistence;

/// Two phones in a room, on virtual time.
class TwoPhones {
  TwoPhones(
    this.async, {
    int hostLatencyMs = 120,
    int clientLatencyMs = 180,
    int seed = 1,
  }) {
    int base() => async.elapsed.inMilliseconds;
    // The client's clock is off by a few seconds and runs 30 ppm fast.
    int clientNow() => (base() * 1.00003).round() + 4321;
    final users = [
      const RoomUser(id: 'host', name: 'H', isHost: true),
      const RoomUser(id: 'client', name: 'C'),
    ];
    final delay = wifiDelay(seed);
    final hostRoom = SimRoom('host', users, delay);
    final clientRoom = SimRoom('client', users, delay)..hostRoom = hostRoom;
    hostRoom.peers['client'] = clientRoom;
    hostAudio = AndroidLikeBackend(base, startLatencyMs: hostLatencyMs);
    clientAudio = AndroidLikeBackend(clientNow, startLatencyMs: clientLatencyMs);
    hub = PlaybackHub(roomManager: hostRoom, nowMs: base);
    host = PlaybackService(
      roomManager: hostRoom,
      files: SimFiles(),
      backend: hostAudio,
      hub: hub,
      nowMs: base,
    );
    client = PlaybackService(
      roomManager: clientRoom,
      files: SimFiles(),
      backend: clientAudio,
      nowMs: clientNow,
      offsetStore: clientOffset,
    );
    async.elapse(const Duration(seconds: 3));
    host.load('song');
    async.elapse(const Duration(seconds: 1));
    host.play();
  }

  final FakeAsync async;
  late final AndroidLikeBackend hostAudio, clientAudio;
  late final PlaybackHub hub;
  late final PlaybackService host, client;
  final clientOffset = OffsetStore(persistence: MemoryPersistence());

  int get dropouts => hostAudio.dropouts + clientAudio.dropouts;
  int get speedChanges => hostAudio.speedChanges + clientAudio.speedChanges;

  /// How far the client's sound is ahead of the host's, in ms.
  double get gap =>
      clientAudio.audiblePosition! - hostAudio.audiblePosition!;

  /// Largest |gap| over the next [seconds] (silence counts as a second).
  double worstGap(int seconds) {
    var worst = 0.0;
    for (var i = 0; i < seconds * 10; i++) {
      async.elapse(const Duration(milliseconds: 100));
      final silent = hostAudio.audiblePosition == null ||
          clientAudio.audiblePosition == null;
      worst = max(worst, silent ? 1000 : gap.abs());
    }
    return worst;
  }

  void dispose() {
    host.dispose();
    client.dispose();
    hub.dispose();
    async.elapse(const Duration(seconds: 1));
  }
}

void main() {
  void phones(
    String name,
    void Function(TwoPhones p) body, {
    int hostLatencyMs = 120,
    int clientLatencyMs = 180,
    int seed = 1,
  }) =>
      test(name, () => fakeAsync((async) {
            final p = TwoPhones(async,
                hostLatencyMs: hostLatencyMs,
                clientLatencyMs: clientLatencyMs,
                seed: seed);
            body(p);
            p.dispose();
          }));

  for (final (h, c, seed) in [(120, 180, 1), (60, 200, 2), (30, 40, 3)]) {
    phones('4 minutes without a dropout ($h/$c ms start latency)', (p) {
      p.async.elapse(const Duration(seconds: 20));
      final worst = p.worstGap(220);
      // ignore: avoid_print
      print('dropouts ${p.dropouts}, speed changes ${p.speedChanges}, '
          'worst gap after 20 s ${worst.toStringAsFixed(1)} ms');
      expect(p.dropouts, 0);
      expect(p.speedChanges, lessThanOrEqualTo(12));
      expect(worst, lessThan(30));
    }, hostLatencyMs: h, clientLatencyMs: c, seed: seed);
  }

  phones('a learned start delay makes the next start line up', (p) {
    p.async.elapse(const Duration(seconds: 20));
    p.host.seek(60000);
    p.async.elapse(const Duration(seconds: 2));
    expect(p.worstGap(20), lessThan(15));
    expect(p.dropouts, 0);
  });

  phones('a short stall is caught up without another dropout', (p) {
    p.async.elapse(const Duration(seconds: 20));
    p.clientAudio.stall(200);
    p.async.elapse(const Duration(seconds: 15));
    expect(p.worstGap(20), lessThan(15));
    expect(p.dropouts, 0);
  });

  phones('a long stall takes one seek', (p) {
    p.async.elapse(const Duration(seconds: 20));
    p.clientAudio.stall(1500);
    p.async.elapse(const Duration(seconds: 15));
    expect(p.worstGap(60), lessThan(30));
    expect(p.dropouts, 1);
  });

  phones('tapping +10 ms moves only this phone, by 10 ms', (p) {
    p.async.elapse(const Duration(seconds: 20));
    final before = p.gap;
    p.clientOffset.set(10);
    p.async.elapse(const Duration(seconds: 10));
    expect(p.gap - before, closeTo(-10, 8));
    expect(p.dropouts, 0);
  });

  test('a player that never lands where asked is not seeked again and again',
      () => fakeAsync((async) {
            final p = TwoPhones(async);
            for (var i = 0; i < 24; i++) {
              p.clientAudio.stall(1500);
              async.elapse(const Duration(seconds: 10));
            }
            expect(p.clientAudio.dropouts, lessThanOrEqualTo(5));
            p.dispose();
          }));
}
