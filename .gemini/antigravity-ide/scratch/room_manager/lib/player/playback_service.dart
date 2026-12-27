// ignore_for_file: avoid_print

/// Per-device synchronized player. See docs/PLAYER_PLAN.md sections 2.4–2.6.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../services/file_transfer_service.dart';
import '../services/room_manager.dart';
import '../sync/clock_sync.dart';
import '../sync/drift_controller.dart';
import '../sync/offset_store.dart';
import 'playback_hub.dart';
import 'playback_state.dart';
import 'sync_player.dart';

/// Runs on every device in a room (the host too).
///
/// * Keeps a [ClockSync] against the host (10 samples on start, 3 every
///   [resyncInterval]). On the host, [hub] is given, the hub's clock is used
///   directly (offset 0) and commands call the hub instead of being sent.
/// * Follows `PLAYER_STATE`: on a new track it waits for the file
///   ([FileTransferService.waitForFile]), loads it into [backend] and reports
///   `PLAYER_READY`; while playing it starts on time ([PlayStartPlanner]: a
///   coarse timer, then a short spin) or, joining late, at a position a little
///   ahead of the room; then corrects drift every [driftInterval].
/// * The local [OffsetStore] value delays (positive) or advances this device
///   and applies live.
class PlaybackService extends ChangeNotifier {
  /// Creates the service and starts clock sync (clients only).
  PlaybackService({
    required this.roomManager,
    required this.files,
    required this.backend,
    this.hub,
    OffsetStore? offsetStore,
    int Function()? nowMs,
    ClockSync? clockSync,
    DriftController? driftController,
    PlayStartPlanner? planner,
    this.outputLatencyMs = 0,
    this.initialSyncSamples = 10,
    this.resyncSamples = 3,
    this.pingInterval = const Duration(milliseconds: 50),
    this.resyncInterval = const Duration(seconds: 15),
    this.driftInterval = const Duration(seconds: 1),
    this.pongTimeout = const Duration(seconds: 1),
    this.fileTimeout = const Duration(minutes: 5),
    this.lateStartLeadMs = 150,
    this.spinMs = 20,
    this.offsetSeekThresholdMs = 60,
    this.settleMs = 1200,
    this.minSeekGapMs = 15000,
  }) : _now = nowMs ?? hub?.nowMs ?? monotonicEpochClock() {
    clock = clockSync ?? ClockSync(nowMs: _now);
    drift = driftController ?? DriftController();
    this.planner = planner ?? PlayStartPlanner();
    _removeHandler = roomManager.addMessageHandler(_onMessage);
    if (offsetStore != null) attachOffsetStore(offsetStore);
    if (hub != null) {
      _initialSync = Future<void>.value();
      _state = hub!.state;
      if (_state.trackHash != null) _onTrackChanged(_state.trackHash);
    } else {
      _initialSync = _syncClock(initialSyncSamples);
      _resyncTimer = Timer.periodic(
        resyncInterval,
        (_) => _syncClock(resyncSamples),
      );
    }
  }

  /// The room connection.
  final RoomManager roomManager;

  /// Where shared files are found ([FileTransferService.waitForFile]).
  final FileTransferService files;

  /// The audio engine.
  final AudioBackend backend;

  /// The hub, on the host device only.
  final PlaybackHub? hub;

  /// Estimated output latency (ms) subtracted from start times.
  final int outputLatencyMs;

  /// Clock samples taken on start.
  final int initialSyncSamples;

  /// Clock samples taken on each re-sync.
  final int resyncSamples;

  /// Gap between clock pings within one sync.
  final Duration pingInterval;

  /// How often the clock is re-synced.
  final Duration resyncInterval;

  /// How often drift is checked while playing.
  final Duration driftInterval;

  /// How long to wait for a CLOCK_PONG.
  final Duration pongTimeout;

  /// How long to wait for a track's file to arrive.
  final Duration fileTimeout;

  /// Joining a playing track, start this far ahead of the room position so
  /// the start can still be timed precisely.
  final int lateStartLeadMs;

  /// The last this-many ms before a start are busy-waited.
  final int spinMs;

  /// An offset change larger than this seeks immediately.
  final int offsetSeekThresholdMs;

  /// How long the audio engine gets after a start or seek before its position
  /// is trusted. Until sound comes out it reports a position that is too far
  /// ahead ([AudioBackend.position]).
  final int settleMs;

  /// Shortest time between two drift corrections by seeking, each of which is
  /// a dropout. Doubles with every such seek until the next start.
  final int minSeekGapMs;

  /// Clock offset to the host.
  late final ClockSync clock;

  /// Drift decision logic.
  late final DriftController drift;

  /// Start timing logic (learns the play() start-up cost).
  late final PlayStartPlanner planner;

  final int Function() _now;
  late final void Function() _removeHandler;
  late final Future<void> _initialSync;
  OffsetStore? _offsetStore;
  int _appliedOffset = 0;

  PlaybackState _state = PlaybackState.idle;
  String? _preparingHash;
  String? _loadedHash;
  bool _isReady = false;
  int? _durationMs;
  int _trackGen = 0;

  int _startGen = 0;
  int? _appliedAnchor;
  int? _appliedPausedAt;
  bool _starting = false;
  bool _nudging = false;
  double? _lastErrorMs;
  DriftAction? _lastAction;
  int? _seekCostMs;
  double? _playingSeekCostMs;
  int _settledAt = 0;
  int? _nextDriftSeekAt;
  int _driftSeeks = 0;

  Timer? _resyncTimer;
  Timer? _startTimer;
  Timer? _nudgeTimer;
  Timer? _driftTimer;
  Timer? _measureTimer;

  final Map<int, Completer<int>> _pongs = {};
  int _pingSeq = 0;
  bool _syncing = false;
  Future<void> _ops = Future<void>.value();
  bool _disposed = false;

  // ------------------------------------------------------------ public state

  /// Latest room playback state.
  PlaybackState get state => _state;

  /// Whether the current track is loaded on this device.
  bool get isReady => _isReady && _loadedHash == _state.trackHash;

  /// Whether this device is the room's controller (may load/play/pause/seek).
  bool get canControl =>
      hub != null ||
      roomManager.users.any((u) => u.id == roomManager.userId && u.isHost);

  /// Completes after the initial clock sync (immediately on the host).
  Future<void> get initialSync => _initialSync;

  /// Estimated `serverClock - localClock` in ms (0 on the host).
  double get syncedOffsetMs => clock.offsetMs;

  /// Best clock RTT in ms (null on the host or before the first pong).
  int? get rttMs => clock.bestRttMs;

  /// The local manual offset in ms (positive = this device plays later).
  int get userOffsetMs => _offsetStore?.offsetMs ?? 0;

  /// The attached offset store, if any.
  OffsetStore? get offsetStore => _offsetStore;

  /// Learned delay between `play()` and audio moving, in ms.
  double get playStartCostMs => planner.playStartCostMs;

  /// Last measured `actual - expected` position error, in ms.
  double? get lastDriftErrorMs => _lastErrorMs;

  /// Last drift correction decided.
  DriftAction? get lastDriftAction => _lastAction;

  /// Track duration on this device (from the loaded file or the state).
  int? get durationMs => _durationMs ?? _state.durationMs;

  /// Current track position in ms: the player's position while it plays,
  /// otherwise where the room is paused.
  int get positionMs {
    if (_state.isPlaying && backend.playing) {
      return backend.position.inMilliseconds;
    }
    if (_state.isPlaying) {
      return math.max(0, _state.positionAt(clock.serverNow()) - userOffsetMs);
    }
    return _state.pausedAtMs;
  }

  /// Track position this device should be at now (while playing).
  int? get expectedPositionNowMs {
    final anchor = _state.anchorServerMs;
    if (!_state.isPlaying || anchor == null) return null;
    return expectedPositionMs(
          serverNow: clock.serverNow(),
          anchorServerMs: anchor,
          userOffsetMs: userOffsetMs,
        ) +
        outputLatencyMs;
  }

  // ------------------------------------------------------------- controller

  /// Loads the shared file with content hash [trackHash] on every device.
  void load(String trackHash, {String? fileName, int? durationMs}) {
    final h = hub;
    if (h != null) {
      h.load(roomManager.userId, trackHash,
          fileName: fileName, durationMs: durationMs);
      return;
    }
    _send(PlayerMessages.load, {
      'trackHash': trackHash,
      'fileName': ?fileName,
      'durationMs': ?durationMs,
    });
  }

  /// Plays from [positionMs] (default: the paused position).
  void play([int? positionMs]) {
    final h = hub;
    if (h != null) {
      h.play(roomManager.userId, positionMs: positionMs);
      return;
    }
    _send(PlayerMessages.play, {'positionMs': ?positionMs});
  }

  /// Pauses the room.
  void pause() {
    final h = hub;
    if (h != null) {
      h.pause(roomManager.userId);
      return;
    }
    _send(PlayerMessages.pause, {});
  }

  /// Seeks the room to [positionMs].
  void seek(int positionMs) {
    final h = hub;
    if (h != null) {
      h.seek(roomManager.userId, positionMs);
      return;
    }
    _send(PlayerMessages.seek, {'positionMs': positionMs});
  }

  /// Uses [store] for the manual offset (replacing any previous store).
  void attachOffsetStore(OffsetStore store) {
    if (identical(store, _offsetStore)) return;
    _offsetStore?.removeListener(_onOffsetChanged);
    _offsetStore = store;
    store.addListener(_onOffsetChanged);
    _onOffsetChanged();
  }

  // ---------------------------------------------------------------- messages

  void _send(String type, Map<String, dynamic> payload) {
    roomManager.sendMessage({'type': type, 'payload': payload});
  }

  void _onMessage(Map<String, dynamic> message) {
    if (_disposed) return;
    final raw = message['payload'];
    final payload = raw is Map ? raw.cast<String, dynamic>() : null;
    if (payload == null) return;
    switch (message['type']) {
      case PlayerMessages.clockPong:
        final id = payload['id'];
        final ts = payload['ts'];
        if (id is num && ts is num) {
          final c = _pongs.remove(id.toInt());
          if (c != null && !c.isCompleted) c.complete(ts.toInt());
        }
      case PlayerMessages.state:
        _applyState(PlaybackState.fromJson(payload));
    }
  }

  // -------------------------------------------------------------- clock sync

  Future<void> _syncClock(int samples) async {
    if (_syncing || _disposed) return;
    _syncing = true;
    try {
      await clock.sync(_requestServerTime,
          samples: samples, interval: pingInterval);
    } finally {
      _syncing = false;
    }
    _notify();
  }

  Future<int> _requestServerTime() {
    if (_disposed) return Future.error(StateError('disposed'));
    final id = ++_pingSeq;
    final c = Completer<int>();
    _pongs[id] = c;
    final rtt = clock.bestRttMs;
    _send(PlayerMessages.clockPing, {'id': id, 't0': _now(), 'rttMs': ?rtt});
    return c.future.timeout(pongTimeout).whenComplete(() => _pongs.remove(id));
  }

  // ----------------------------------------------------------- state machine

  void _applyState(PlaybackState next) {
    _state = next;
    if (next.trackHash != _preparingHash) _onTrackChanged(next.trackHash);
    // After a reconnect the host no longer knows that this device is ready.
    if (hub == null && isReady && next.ready[roomManager.userId] == false) {
      _sendReady(_loadedHash!, true, _durationMs);
    }
    _reconcile();
    _notify();
  }

  void _onTrackChanged(String? hash) {
    _trackGen++;
    _preparingHash = hash;
    _loadedHash = null;
    _isReady = false;
    _durationMs = null;
    _appliedPausedAt = null;
    _stopPlayback();
    if (hash != null) unawaited(_prepare(hash, _trackGen));
  }

  Future<void> _prepare(String hash, int gen) async {
    bool stale() => _disposed || gen != _trackGen;
    try {
      final path = await files.waitForFile(hash, timeout: fileTimeout);
      if (stale()) return;
      if (path == null) {
        print('[PLAYBACK] File $hash not available');
        _sendReady(hash, false, null);
        return;
      }
      Duration? dur;
      await _enqueue(() async => dur = await backend.setFilePath(path));
      if (stale()) return;
      _loadedHash = hash;
      _isReady = true;
      _durationMs = dur?.inMilliseconds;
      _appliedPausedAt = 0;
      _sendReady(hash, true, _durationMs);
      _reconcile();
      _notify();
    } catch (e) {
      print('[PLAYBACK] Failed to load $hash: $e');
      if (!stale()) _sendReady(hash, false, null);
    }
  }

  void _sendReady(String hash, bool ready, int? durationMs) {
    final h = hub;
    if (h != null) {
      h.ready(roomManager.userId, hash, ready: ready, durationMs: durationMs);
      return;
    }
    _send(PlayerMessages.ready, {
      'trackHash': hash,
      'ready': ready,
      'durationMs': ?durationMs,
    });
  }

  void _reconcile() {
    if (_disposed || !isReady) return;
    final anchor = _state.anchorServerMs;
    if (_state.isPlaying && anchor != null) {
      if (_appliedAnchor != anchor) {
        unawaited(_start(anchor).catchError((Object e) {
          print('[PLAYBACK] Start failed: $e');
        }));
      }
      return;
    }
    final pausedAt = _state.pausedAtMs;
    if (_appliedAnchor != null || _starting || backend.playing) {
      _stopPlayback(seekTo: pausedAt);
    } else if (_appliedPausedAt != pausedAt) {
      _appliedPausedAt = pausedAt;
      unawaited(_enqueue(() => backend.seek(Duration(milliseconds: pausedAt))));
    }
  }

  /// Cancels any start or correction in progress and pauses the backend.
  void _stopPlayback({int? seekTo}) {
    _startGen++;
    _cancelTimers();
    _starting = false;
    _appliedAnchor = null;
    drift.reset();
    final wasNudging = _nudging;
    _nudging = false;
    if (seekTo != null) _appliedPausedAt = seekTo;
    unawaited(_enqueue(() async {
      if (backend.playing) await backend.pause();
      if (wasNudging) await backend.setSpeed(1.0);
      if (seekTo != null) await backend.seek(Duration(milliseconds: seekTo));
    }));
  }

  void _cancelTimers() {
    _startTimer?.cancel();
    _nudgeTimer?.cancel();
    _driftTimer?.cancel();
    _measureTimer?.cancel();
    _startTimer = _nudgeTimer = _driftTimer = _measureTimer = null;
    _nextDriftSeekAt = null;
    _driftSeeks = 0;
  }

  Future<void> _start(int anchor) async {
    final gen = ++_startGen;
    _cancelTimers();
    _appliedAnchor = anchor;
    _appliedPausedAt = null;
    _starting = true;
    drift.resettle();
    final wasNudging = _nudging;
    _nudging = false;
    bool stale() => _disposed || gen != _startGen;

    await _initialSync;
    if (stale()) return;
    await _enqueue(() async {
      if (backend.playing) await backend.pause();
      if (wasNudging) await backend.setSpeed(1.0);
    });
    if (stale()) return;

    final now = _now();
    final serverNow = clock.toServer(now);
    final offset = userOffsetMs;
    // Start where the hub anchored (pausedAtMs, heard at anchor + it + our
    // offset), or, if that moment is (nearly) past, at the room position a
    // little ahead of now. Position s is heard at server time
    // anchor + s + offset; the player must be outputLatency ahead of that.
    final s = math.max(
      _state.pausedAtMs,
      serverNow + lateStartLeadMs - anchor - offset,
    );
    final target = clock.toLocal(anchor + s + offset) - outputLatencyMs;
    final plan = planner.plan(
      targetLocalMs: target,
      nowMs: now,
      startPositionMs: s,
    );

    final seekTo = switch (plan) {
      PlayAt(:final positionMs) => positionMs,
      PlayLate(:final positionMs) => positionMs,
    };
    final t0 = _now();
    await _enqueue(() => backend.seek(Duration(milliseconds: seekTo)));
    _recordSeekCost(_now() - t0);
    if (stale()) return;

    switch (plan) {
      case PlayAt(:final playAtLocalMs):
        final wait = playAtLocalMs - _now() - spinMs;
        if (wait > 0) {
          _startTimer = Timer(Duration(milliseconds: wait),
              () => _spinAndPlay(gen, playAtLocalMs, seekTo));
        } else {
          _spinAndPlay(gen, playAtLocalMs, seekTo);
        }
      case PlayLate():
        await _doPlay(gen, seekTo);
    }
  }

  void _spinAndPlay(int gen, int playAtLocalMs, int startPos) {
    _startTimer = null;
    if (_disposed || gen != _startGen) return;
    final guard = Stopwatch()..start();
    while (_now() < playAtLocalMs &&
        guard.elapsedMilliseconds <= spinMs + 10) {
      // Busy-wait the last few ms: Timers are only accurate to a few ms.
    }
    unawaited(_doPlay(gen, startPos));
  }

  Future<void> _doPlay(int gen, int startPos) async {
    final calledAt = _now();
    await backend.play();
    if (_disposed || gen != _startGen) return;
    _starting = false;
    _settle(calledAt, startPos, planner.recordPlayStartCost);
    _driftTimer = Timer.periodic(driftInterval, (_) => driftTick());
    _notify();
  }

  /// Leaves the audio engine alone for [settleMs] after a start or seek to
  /// [fromPos] requested at [calledAt], then hands [record] how long it took
  /// until sound came out.
  void _settle(int calledAt, int fromPos, void Function(int costMs) record) {
    _settledAt = calledAt + settleMs;
    final gen = _startGen;
    _measureTimer?.cancel();
    _measureTimer = Timer(Duration(milliseconds: settleMs), () {
      _measureTimer = null;
      if (_disposed || gen != _startGen) return;
      if (!backend.playing || backend.buffering) return;
      final moved = backend.position.inMilliseconds - fromPos;
      final cost = _now() - calledAt - moved;
      // Near 0 also means that the engine has not corrected its position.
      if (moved > 0 && cost >= 5) record(cost);
    });
  }

  /// Seeks while playing so that this device is where the room is once sound
  /// comes out again.
  void _seekWhilePlaying() {
    final gen = _startGen;
    _settledAt = _now() + settleMs;
    unawaited(_enqueue(() async {
      final expected = expectedPositionNowMs;
      if (gen != _startGen || expected == null) return;
      final to = math.max(0, expected + _playingSeekCost);
      final calledAt = _now();
      _settle(calledAt, to, (cost) {
        final prev = _playingSeekCostMs;
        _playingSeekCostMs =
            prev == null ? cost.toDouble() : prev + 0.3 * (cost - prev);
        drift.seekCostMs = _playingSeekCost;
      });
      await backend.seek(Duration(milliseconds: to));
    }));
  }

  /// Silence caused by a seek while playing. Until it has been measured, it is
  /// taken to be a paused seek plus a start.
  int get _playingSeekCost =>
      (_playingSeekCostMs ?? (_seekCostMs ?? 0) + planner.playStartCostMs)
          .round();

  void _recordSeekCost(int ms) {
    if (ms < 0 || ms > 1000) return;
    final prev = _seekCostMs;
    final next = prev == null ? ms : (prev + 0.3 * (ms - prev)).round();
    _seekCostMs = next;
    planner.seekCostMs = next;
    drift.seekCostMs = _playingSeekCost;
  }

  // ------------------------------------------------------------------ drift

  /// Checks the position once and applies a correction. Runs every
  /// [driftInterval] while playing; public so tests can drive it.
  @visibleForTesting
  DriftAction? driftTick() {
    final expected = expectedPositionNowMs;
    if (_disposed ||
        expected == null ||
        _starting ||
        _nudging ||
        !backend.playing) {
      return null;
    }
    if (backend.buffering) {
      _settledAt = _now() + settleMs;
      drift.reset();
      return null;
    }
    if (_now() < _settledAt) return null;
    final dur = durationMs;
    if (expected < 0 || (dur != null && expected > dur)) return null;
    final actual = backend.position.inMilliseconds;
    _lastErrorMs = (actual - expected).toDouble();
    final nextSeekAt = _nextDriftSeekAt;
    final action = drift.update(
      expectedMs: expected,
      actualMs: actual,
      allowSeek: nextSeekAt == null || _now() >= nextSeekAt,
    );
    _apply(action);
    return action;
  }

  void _apply(DriftAction action) {
    switch (action) {
      case DriftNone():
        return;
      case DriftNudge(:final speed, :final durationMs):
        _lastAction = action;
        final gen = _startGen;
        _nudging = true;
        unawaited(_enqueue(() => backend.setSpeed(speed)));
        _nudgeTimer = Timer(Duration(milliseconds: durationMs), () {
          _nudgeTimer = null;
          if (_disposed || gen != _startGen) return;
          _nudging = false;
          drift.reset();
          unawaited(_enqueue(() => backend.setSpeed(1.0)));
        });
      case DriftSeek():
        _lastAction = action;
        _nextDriftSeekAt = _now() + (minSeekGapMs << math.min(_driftSeeks, 4));
        _driftSeeks++;
        _seekWhilePlaying();
    }
    _notify();
  }

  void _onOffsetChanged() {
    final now = userOffsetMs;
    final delta = now - _appliedOffset;
    _appliedOffset = now;
    if (delta == 0 || _disposed) return;
    final anchor = _state.anchorServerMs;
    if (!_state.isPlaying || anchor == null || _appliedAnchor == null) {
      _notify();
      return;
    }
    if (_starting) {
      // Not playing yet: re-plan the start with the new offset.
      _appliedAnchor = null;
      _reconcile();
      _notify();
      return;
    }
    drift.resettle();
    if (_nudging) {
      _nudgeTimer?.cancel();
      _nudgeTimer = null;
      _nudging = false;
      unawaited(_enqueue(() => backend.setSpeed(1.0)));
    }
    if (delta.abs() > offsetSeekThresholdMs) {
      _lastAction = DriftSeek(
        math.max(0, expectedPositionNowMs! + _playingSeekCost),
      );
      _seekWhilePlaying();
    }
    _notify();
  }

  // ------------------------------------------------------------------- misc

  /// Runs backend operations one after another. The returned future fails if
  /// [op] fails; the queue itself carries on (errors are logged).
  Future<void> _enqueue(Future<void> Function() op) {
    final next = _ops.then((_) => _disposed ? null : op());
    _ops = next.catchError((Object e) {
      print('[PLAYBACK] Audio backend error: $e');
    });
    return next;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _startGen++;
    _trackGen++;
    _cancelTimers();
    _resyncTimer?.cancel();
    _removeHandler();
    _offsetStore?.removeListener(_onOffsetChanged);
    for (final c in _pongs.values) {
      if (!c.isCompleted) c.completeError(StateError('disposed'));
    }
    _pongs.clear();
    unawaited(_ops.whenComplete(backend.dispose));
    super.dispose();
  }
}
