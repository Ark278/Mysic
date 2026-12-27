// Shared helpers for the player tests: a fake audio backend and a loopback
// room (real RoomManager sockets) with one PlaybackService per device.
// ignore_for_file: avoid_print

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:room_manager/player/playback_hub.dart';
import 'package:room_manager/player/playback_service.dart';
import 'package:room_manager/player/sync_player.dart';
import 'package:room_manager/services/file_transfer_service.dart';
import 'package:room_manager/services/room_manager.dart';
import 'package:room_manager/sync/clock_sync.dart';
import 'package:room_manager/sync/offset_store.dart';

const roomCode = 'PLAY42';

Future<int> freePort() async {
  final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final p = s.port;
  await s.close();
  return p;
}

Future<void> waitUntil(
  bool Function() cond, {
  Duration timeout = const Duration(seconds: 5),
  String reason = 'condition',
}) async {
  final sw = Stopwatch()..start();
  while (!cond()) {
    if (sw.elapsed > timeout) {
      throw TimeoutException('Timed out waiting for $reason');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

Future<void> sleepMs(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

/// Audio backend that models position from a local clock.
///
/// [startLatencyMs] delays the moment audio starts moving after play();
/// [rate] multiplies the speed (e.g. 1.03 = runs 3% fast) to simulate drift.
class FakeAudioBackend implements AudioBackend {
  FakeAudioBackend(
    this.now, {
    this.startLatencyMs = 0,
    this.rate = 1.0,
    this.fileDurationMs = 180000,
  });

  final int Function() now;
  int startLatencyMs;
  double rate;
  final int fileDurationMs;

  String? path;
  bool _playing = false;
  double _basePos = 0;
  int _movingFrom = 0;
  double _speed = 1.0;

  /// Local times play() was called.
  final List<int> playCalls = [];

  /// Seek targets in ms.
  final List<int> seeks = [];

  /// Speeds set.
  final List<double> speeds = [];
  int pauses = 0;
  bool disposed = false;

  double get speed => _speed;

  double _pos() {
    if (!_playing) return _basePos;
    final elapsed = now() - _movingFrom;
    if (elapsed <= 0) return _basePos;
    return _basePos + elapsed * _speed * rate;
  }

  void _rebase() {
    final t = now();
    if (_playing && t >= _movingFrom) {
      _basePos = _pos();
      _movingFrom = t;
    }
  }

  /// Instantly shifts the position by [ms] (simulates a glitch).
  void jump(int ms) {
    _rebase();
    _basePos += ms;
  }

  @override
  Future<Duration?> setFilePath(String path) async {
    this.path = path;
    _basePos = 0;
    return Duration(milliseconds: fileDurationMs);
  }

  @override
  Duration? get duration =>
      path == null ? null : Duration(milliseconds: fileDurationMs);

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position.inMilliseconds);
    _basePos = position.inMilliseconds.toDouble();
    if (_playing) _movingFrom = max(_movingFrom, now());
  }

  @override
  Future<void> play() async {
    final t = now();
    playCalls.add(t);
    if (_playing) return;
    _playing = true;
    _movingFrom = t + startLatencyMs;
  }

  @override
  Future<void> pause() async {
    pauses++;
    _basePos = _pos();
    _playing = false;
  }

  @override
  Future<void> setSpeed(double speed) async {
    _rebase();
    speeds.add(speed);
    _speed = speed;
  }

  @override
  Duration get position => Duration(milliseconds: _pos().round());

  @override
  Stream<Duration> get positionStream => const Stream.empty();

  @override
  bool get playing => _playing;

  @override
  bool get buffering => false;

  @override
  Future<void> dispose() async => disposed = true;
}

class MemoryPersistence implements OffsetPersistence {
  final Map<String, int> values = {};
  @override
  Future<int?> read(String key) async => values[key];
  @override
  Future<void> write(String key, int value) async => values[key] = value;
}

class PDevice {
  PDevice(this.name, this.userId, this.now, this.storage);
  final String name;
  final String userId;
  final int Function() now;
  final Directory storage;
  late RoomManager rm;
  late FileTransferService files;
  late FakeAudioBackend backend;
  late PlaybackService svc;
  late OffsetStore offset;
  PlaybackHub? hub;
  final List<Map<String, dynamic>> received = [];

  /// Server time at which this device's backend was last told to play.
  int lastPlayServerMs() => svc.clock.toServer(backend.playCalls.last);
}

/// A room on loopback. Each device gets its own clock: the shared base clock
/// plus a fixed skew, so clock sync has real work to do.
class PlayerHarness {
  late Directory root;
  late int port;
  final int Function() base = monotonicEpochClock();
  final List<PDevice> devices = [];
  final List<PlaybackHub> hubs = [];
  Uint8List? trackBytes;
  late String trackHash;

  Future<void> setUp() async {
    root = await Directory.systemTemp.createTemp('player_it_');
    port = await freePort();
    final r = Random(7);
    trackBytes = Uint8List.fromList(List.generate(4096, (_) => r.nextInt(256)));
    trackHash = sha256.convert(trackBytes!).toString();
  }

  Future<void> tearDown() async {
    for (final d in devices.reversed) {
      try {
        d.svc.dispose();
      } catch (_) {}
      d.hub?.dispose();
      try {
        if (d.rm.isHost) {
          await d.rm.endRoom();
        }
        d.rm.dispose();
      } catch (_) {}
      d.files.dispose();
    }
    await sleepMs(20);
    try {
      await root.delete(recursive: true);
    } catch (_) {}
  }

  int Function() _clock(int skew) => () => base() + skew;

  Future<PDevice> _device(String name, String userId, int skew,
      {bool withTrack = true}) async {
    final dir = await Directory('${root.path}/store_$name').create();
    if (withTrack) await File('${dir.path}/track.mp3').writeAsBytes(trackBytes!);
    final d = PDevice(name, userId, _clock(skew), dir);
    d.files = FileTransferService()..customStoragePath = dir.path;
    d.backend = FakeAudioBackend(d.now);
    d.offset = OffsetStore(persistence: MemoryPersistence());
    devices.add(d);
    return d;
  }

  PlaybackService _service(PDevice d,
          {Duration driftInterval = const Duration(hours: 1)}) =>
      PlaybackService(
        roomManager: d.rm,
        files: d.files,
        backend: d.backend,
        hub: d.hub,
        offsetStore: d.offset,
        nowMs: d.now,
        pingInterval: const Duration(milliseconds: 5),
        driftInterval: driftInterval,
        fileTimeout: const Duration(seconds: 5),
        settleMs: 60,
      );

  /// Host device: server + hub (+ service unless [withService] is false).
  Future<PDevice> host({
    int skew = 0,
    bool withService = true,
    Duration readyTimeout = const Duration(seconds: 3),
  }) async {
    final d = await _device('host', 'u_host', skew);
    d.rm = await RoomManager.createHost(
      port: port,
      userId: d.userId,
      userName: 'Host',
      deviceId: 'dev_host',
      roomCode: roomCode,
    );
    d.rm.addMessageHandler(d.received.add);
    d.hub = PlaybackHub(
      roomManager: d.rm,
      nowMs: d.now,
      readyTimeout: readyTimeout,
    );
    hubs.add(d.hub!);
    if (withService) d.svc = _service(d);
    return d;
  }

  Future<PDevice> client(
    String name, {
    int skew = 0,
    bool withService = true,
    bool withTrack = true,
    Duration driftInterval = const Duration(hours: 1),
    int? via,
    Duration reconnectWindow = Duration.zero,
  }) async {
    final d = await _device(name, 'u_$name', skew, withTrack: withTrack);
    d.rm = await RoomManager.createClient(
      host: '127.0.0.1',
      port: via ?? port,
      userId: d.userId,
      userName: name,
      deviceId: 'dev_$name',
      roomCode: roomCode,
      reconnectWindow: reconnectWindow,
    );
    d.rm.addMessageHandler(d.received.add);
    if (withService) d.svc = _service(d, driftInterval: driftInterval);
    return d;
  }

  /// Waits until the host sees [n] users.
  Future<void> waitMembers(PDevice host, int n) =>
      waitUntil(() => host.rm.users.length == n, reason: '$n members');

  /// Waits until every device with a service finished its initial sync.
  Future<void> synced(List<PDevice> ds) =>
      Future.wait(ds.map((d) => d.svc.initialSync));
}
