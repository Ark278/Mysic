// A simulated phone for the playback tests: an audio backend that behaves
// like just_audio on Android, and an in-memory room with Wi-Fi-like delays.
// Everything runs on virtual time (fake_async).
import 'dart:async';
import 'dart:math';

import 'package:room_manager/models/room_user.dart';
import 'package:room_manager/player/sync_player.dart';
import 'package:room_manager/services/file_transfer_service.dart';
import 'package:room_manager/services/room_manager.dart';

/// Models what just_audio reports on Android, which differs from a perfect
/// player in the ways that matter for sync:
///
/// * [position] is extrapolated from the last player event, so right after
///   play() or a seek it already moves although nothing is audible yet.
/// * Audio starts [startLatencyMs] after play(). Only then does a player event
///   correct the reported position.
/// * A seek while playing silences the audio for [seekMs] + [startLatencyMs].
class AndroidLikeBackend implements AudioBackend {
  AndroidLikeBackend(
    this.now, {
    this.startLatencyMs = 120,
    this.seekMs = 60,
    this.fileDurationMs = 600000,
  });

  /// Local clock in ms.
  final int Function() now;
  final int startLatencyMs;
  final int seekMs;
  final int fileDurationMs;

  // What is really coming out of the speaker.
  double _audioPos = 0;
  int _audioSince = 0;
  bool _audible = false;

  // What the last player event said.
  double _eventPos = 0;
  int _eventTime = 0;

  bool _playing = false;
  bool _ready = true;
  double _speed = 1.0;
  int _gen = 0;

  /// Dropouts: seeks made while playing.
  int dropouts = 0;

  /// Number of speed changes.
  int speedChanges = 0;

  /// Track position audible now, or null while silent.
  double? get audiblePosition =>
      _audible ? _audioPos + (now() - _audioSince) * _speed : null;

  void _event() {
    _eventPos = audiblePosition ?? _audioPos;
    _eventTime = now();
  }

  void _startAudio(int gen) {
    Timer(Duration(milliseconds: startLatencyMs), () {
      if (gen != _gen) return;
      _audible = true;
      _audioSince = now();
      _event();
    });
  }

  void _silence() {
    _audioPos = audiblePosition ?? _audioPos;
    _audible = false;
    _gen++;
  }

  /// The audio stops for [ms], e.g. because the phone was busy.
  void stall(int ms) {
    _silence();
    final gen = _gen;
    Timer(Duration(milliseconds: ms - startLatencyMs), () => _startAudio(gen));
  }

  @override
  Future<Duration?> setFilePath(String path) async =>
      Duration(milliseconds: fileDurationMs);

  @override
  Duration? get duration => Duration(milliseconds: fileDurationMs);

  @override
  Future<void> seek(Duration position) async {
    if (_playing) dropouts++;
    _silence();
    final gen = _gen;
    _audioPos = position.inMilliseconds.toDouble();
    _event();
    _ready = false;
    await Future<void>.delayed(Duration(milliseconds: seekMs));
    if (gen != _gen) return;
    _ready = true;
    _event();
    if (_playing) _startAudio(gen);
  }

  @override
  Future<void> play() async {
    if (_playing) return;
    _playing = true;
    _eventTime = now();
    _startAudio(_gen);
  }

  @override
  Future<void> pause() async {
    _silence();
    _playing = false;
    _event();
  }

  @override
  Future<void> setSpeed(double speed) async {
    if (speed == _speed) return;
    speedChanges++;
    if (_audible) {
      _audioPos = audiblePosition!;
      _audioSince = now();
      _event();
    }
    _speed = speed;
  }

  @override
  Duration get position => Duration(
    milliseconds:
        (_playing && _ready
                ? _eventPos + (now() - _eventTime) * _speed
                : _eventPos)
            .round(),
  );

  @override
  Stream<Duration> get positionStream => const Stream.empty();

  @override
  bool get playing => _playing;

  @override
  bool get buffering => !_ready;

  @override
  Future<void> dispose() async => _silence();
}

/// In-memory stand-in for the room connection. The host relays to [peers]
/// with one-way delays drawn from [delayMs].
class SimRoom implements RoomManager {
  SimRoom(this.userId, this.users, this.delayMs);

  @override
  final String userId;
  @override
  final List<RoomUser> users;

  /// One-way network delay of the next message.
  final int Function() delayMs;

  SimRoom? hostRoom;
  final Map<String, SimRoom> peers = {};
  bool Function(String, Map<String, dynamic>)? _hook;
  final List<void Function(Map<String, dynamic>)> _handlers = [];

  void _deliver(Map<String, dynamic> m) {
    for (final h in [..._handlers]) {
      h(m);
    }
  }

  @override
  void sendMessage(Map<String, dynamic> message) {
    final host = hostRoom;
    if (host != null) {
      Timer(
        Duration(milliseconds: delayMs()),
        () => host._hook?.call(userId, message),
      );
      return;
    }
    _deliver(message);
    for (final id in peers.keys) {
      sendToClient(id, message);
    }
  }

  @override
  void sendToClient(String userId, Map<String, dynamic> message) => Timer(
    Duration(milliseconds: delayMs()),
    () => peers[userId]!._deliver(message),
  );

  @override
  dynamic noSuchMethod(Invocation i) {
    switch (i.memberName) {
      case #addMessageHandler:
        final h = i.positionalArguments.first as void Function(
            Map<String, dynamic>);
        _handlers.add(h);
        return () {
          _handlers.remove(h);
        };
      case #addHostHook:
        _hook = i.positionalArguments.first as bool Function(
            String, Map<String, dynamic>);
        return () {
          _hook = null;
        };
      case #addListener || #removeListener:
        return null;
    }
    return super.noSuchMethod(i);
  }
}

/// Every file is already on the device.
class SimFiles implements FileTransferService {
  @override
  Future<String?> waitForFile(
    String sha256, {
    Duration timeout = Duration.zero,
  }) async => '/$sha256';

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// Wi-Fi delays on a phone: usually a few ms, sometimes much longer because
/// the radio was asleep.
int Function() wifiDelay(int seed) {
  final r = Random(seed);
  return () => r.nextInt(100) < 25 ? 20 + r.nextInt(120) : 2 + r.nextInt(8);
}
