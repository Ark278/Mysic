// ignore_for_file: avoid_print

/// Host-side authority for the room clock and playback state.
/// See docs/PLAYER_PLAN.md sections 2.1–2.3.
library;

import 'dart:async';
import 'dart:math' as math;

import '../services/room_manager.dart';
import '../sync/clock_sync.dart';
import 'playback_state.dart';

/// Runs on the host device only, next to its [RoomManager] server.
///
/// * Answers `CLOCK_PING` with `CLOCK_PONG {…ping payload, ts}` to the sender
///   only, `ts` taken from [nowMs] (the room's server clock).
/// * Owns the [PlaybackState]; consumes `PLAYER_*` commands from clients via a
///   host hook (so they are never relayed) and broadcasts `PLAYER_STATE` on
///   every change and to members that join.
/// * Only the room's host user (or the host device itself) may LOAD, PLAY,
///   PAUSE or SEEK. Any member may report READY for itself.
///
/// The host's own PlaybackService calls [load], [play], [pause], [seek] and
/// [ready] directly with the host's userId instead of sending messages.
class PlaybackHub {
  /// Creates a hub and hooks it into [roomManager] (which must be hosting).
  PlaybackHub({
    required this.roomManager,
    int Function()? nowMs,
    this.readyTimeout = const Duration(seconds: 3),
    this.minLeadMs = 500,
    this.rttLeadFactor = 3,
    this.endGraceMs = 400,
  }) : nowMs = nowMs ?? monotonicEpochClock() {
    _unhook = roomManager.addHostHook(_onClientMessage);
    roomManager.addListener(_onRoomChanged);
    _knownMembers = _members();
  }

  /// The room server this hub runs next to.
  final RoomManager roomManager;

  /// The room's server clock (ms). Pongs and anchors use it.
  final int Function() nowMs;

  /// How long PLAY waits for members that are not ready yet.
  final Duration readyTimeout;

  /// Minimum lead between a PLAY/SEEK and the moment audio starts.
  final int minLeadMs;

  /// Lead is at least this many times the worst RTT reported by members.
  final int rttLeadFactor;

  /// How long after the last note a song counts as over, so that phones with
  /// a positive sync offset (which play later) are not cut off.
  final int endGraceMs;

  /// Called when a song has played to its end. Return true after starting
  /// another one; otherwise the room is left paused at the end.
  bool Function()? onTrackEnded;

  PlaybackState _state = PlaybackState.idle;
  late final void Function() _unhook;
  Set<String> _knownMembers = {};
  final Map<String, int> _rttByUser = {};
  int? _pendingPlayPos;
  Timer? _pendingTimer;
  Timer? _endTimer;
  bool _disposed = false;

  /// Current room playback state.
  PlaybackState get state => _state;

  /// Lead used for the next PLAY/SEEK: `max(minLeadMs, factor × worst RTT)`.
  int get leadMs {
    final worst = _rttByUser.values.fold<int>(0, math.max);
    return math.max(minLeadMs, rttLeadFactor * worst);
  }

  /// Whether a PLAY is waiting for members to become ready.
  bool get hasPendingPlay => _pendingPlayPos != null;

  /// Whether the room is playing or about to.
  bool get wantsPlaying => _state.isPlaying || hasPendingPlay;

  Set<String> _members() => roomManager.users.map((u) => u.id).toSet();

  /// Whether [userId] may control playback.
  bool isController(String userId) =>
      userId == roomManager.userId ||
      roomManager.users.any((u) => u.id == userId && u.isHost);

  /// Records a member's measured clock RTT (sent with its CLOCK_PINGs).
  void reportRtt(String userId, int rttMs) {
    if (rttMs < 0) return;
    _rttByUser[userId] = rttMs;
  }

  // ---------------------------------------------------------------- commands

  /// Loads the track with content hash [trackHash]. Returns false if [from]
  /// may not control playback.
  bool load(String from, String trackHash, {String? fileName, int? durationMs}) {
    if (!_allowed(from, PlayerMessages.load)) return false;
    _cancelPending();
    _setState(PlaybackState(
      trackHash: trackHash,
      fileName: fileName,
      durationMs: durationMs,
      status: PlaybackStatus.preparing,
      ready: {for (final m in _members()) m: false},
    ));
    return true;
  }

  /// Takes the current track off: nothing is loaded any more.
  bool unload(String from) {
    if (!_allowed(from, PlayerMessages.load)) return false;
    _cancelPending();
    _setState(PlaybackState.idle);
    return true;
  }

  /// Starts playing from [positionMs] (default: where it is paused) once all
  /// members are ready, or after [readyTimeout].
  bool play(String from, {int? positionMs}) {
    if (!_allowed(from, PlayerMessages.play)) return false;
    if (_state.trackHash == null) return false;
    final pos = _clampPos(positionMs ?? _state.positionAt(nowMs()));
    if (_state.allReady(_members())) {
      _cancelPending();
      _startAt(pos);
      return true;
    }
    _pendingPlayPos = pos;
    _pendingTimer ??= Timer(readyTimeout, () {
      _pendingTimer = null;
      final p = _pendingPlayPos;
      if (p == null || _disposed) return;
      _pendingPlayPos = null;
      _startAt(p);
    });
    return true;
  }

  /// Pauses, remembering the current position.
  bool pause(String from) {
    if (!_allowed(from, PlayerMessages.pause)) return false;
    _cancelPending();
    if (_state.status != PlaybackStatus.playing) return true;
    _setState(_state.copyWith(
      status: PlaybackStatus.paused,
      pausedAtMs: _clampPos(_state.positionAt(nowMs())),
      clearAnchor: true,
    ));
    return true;
  }

  /// Moves to [positionMs]. While playing this re-anchors with a fresh lead
  /// so every device can seek and restart together.
  bool seek(String from, int positionMs) {
    if (!_allowed(from, PlayerMessages.seek)) return false;
    if (_state.trackHash == null) return false;
    final pos = _clampPos(positionMs);
    if (_pendingPlayPos != null) {
      _pendingPlayPos = pos;
      _setState(_state.copyWith(pausedAtMs: pos));
    } else if (_state.status == PlaybackStatus.playing) {
      _startAt(pos);
    } else {
      _setState(_state.copyWith(pausedAtMs: pos));
    }
    return true;
  }

  /// Marks [from] as (not) ready for [trackHash]. Ignored for stale tracks
  /// and non-members.
  void ready(String from, String trackHash, {bool ready = true, int? durationMs}) {
    if (_disposed || trackHash != _state.trackHash) return;
    if (!_members().contains(from)) return;
    var next = _state.copyWith(
      ready: {..._state.ready, from: ready},
      durationMs: _state.durationMs ?? durationMs,
    );
    if (next.status == PlaybackStatus.preparing &&
        _pendingPlayPos == null &&
        next.allReady(_members())) {
      next = next.copyWith(status: PlaybackStatus.paused);
    }
    _setState(next);
    _checkPending();
  }

  // ----------------------------------------------------------------- helpers

  bool _allowed(String from, String type) {
    if (_disposed) return false;
    if (isController(from)) return true;
    print('[PLAYBACK HUB] Rejected $type from non-host $from');
    return false;
  }

  int _clampPos(int pos) {
    final d = _state.durationMs;
    if (pos < 0) return 0;
    if (d != null && pos > d) return d;
    return pos;
  }

  void _startAt(int positionMs) {
    _setState(_state.copyWith(
      status: PlaybackStatus.playing,
      anchorServerMs: nowMs() + leadMs - positionMs,
      pausedAtMs: positionMs,
    ));
  }

  void _cancelPending() {
    _pendingTimer?.cancel();
    _pendingTimer = null;
    _pendingPlayPos = null;
  }

  void _checkPending() {
    final p = _pendingPlayPos;
    if (p == null || !_state.allReady(_members())) return;
    _cancelPending();
    _startAt(p);
  }

  void _setState(PlaybackState next) {
    if (_disposed) return;
    if (next == _state) return;
    _state = next;
    _scheduleEnd();
    _broadcast();
  }

  /// Arms [_endTimer] for the end of the playing song, once its duration is
  /// known.
  void _scheduleEnd() {
    _endTimer?.cancel();
    _endTimer = null;
    final anchor = _state.anchorServerMs;
    final duration = _state.durationMs;
    if (!_state.isPlaying || anchor == null || duration == null) return;
    if (duration <= 0) return;
    final wait = anchor + duration + endGraceMs - nowMs();
    _endTimer = Timer(Duration(milliseconds: math.max(0, wait)), () {
      _endTimer = null;
      if (_disposed) return;
      if (onTrackEnded?.call() ?? false) return;
      _setState(_state.copyWith(
        status: PlaybackStatus.paused,
        pausedAtMs: duration,
        clearAnchor: true,
      ));
    });
  }

  void _broadcast() {
    roomManager.sendMessage({
      'type': PlayerMessages.state,
      'payload': _state.toJson(),
    });
  }

  void _onRoomChanged() {
    if (_disposed) return;
    final members = _members();
    final joined = members.difference(_knownMembers);
    final left = _knownMembers.difference(members);
    _knownMembers = members;
    if (joined.isEmpty && left.isEmpty) return;
    for (final id in left) {
      _rttByUser.remove(id);
    }

    var changed = false;
    if (_state.trackHash != null) {
      final ready = {for (final m in members) m: _state.ready[m] ?? false};
      if (ready.length != _state.ready.length ||
          ready.entries.any((e) => _state.ready[e.key] != e.value)) {
        _state = _state.copyWith(ready: ready);
        changed = true;
      }
    }
    if (changed) {
      _broadcast(); // reaches the joined members too
    } else {
      final msg = {'type': PlayerMessages.state, 'payload': _state.toJson()};
      for (final id in joined) {
        roomManager.sendToClient(id, msg);
      }
    }
    _checkPending();
  }

  bool _onClientMessage(String sender, Map<String, dynamic> message) {
    final type = message['type'];
    final raw = message['payload'];
    final p = raw is Map ? raw.cast<String, dynamic>() : <String, dynamic>{};
    switch (type) {
      case PlayerMessages.clockPing:
        final rtt = p['rttMs'];
        if (rtt is num) reportRtt(sender, rtt.toInt());
        roomManager.sendToClient(sender, {
          'type': PlayerMessages.clockPong,
          'payload': {...p, 'ts': nowMs()},
        });
        return true;
      case PlayerMessages.load:
        final hash = p['trackHash'];
        if (hash is String) {
          load(sender, hash,
              fileName: p['fileName'] as String?,
              durationMs: (p['durationMs'] as num?)?.toInt());
        }
        return true;
      case PlayerMessages.ready:
        final hash = p['trackHash'];
        if (hash is String) {
          ready(sender, hash,
              ready: p['ready'] != false,
              durationMs: (p['durationMs'] as num?)?.toInt());
        }
        return true;
      case PlayerMessages.play:
        play(sender, positionMs: (p['positionMs'] as num?)?.toInt());
        return true;
      case PlayerMessages.pause:
        pause(sender);
        return true;
      case PlayerMessages.seek:
        final pos = p['positionMs'];
        if (pos is num) seek(sender, pos.toInt());
        return true;
      case PlayerMessages.state:
      case PlayerMessages.playlist:
        return true; // only the host broadcasts state; drop forgeries
      case PlayerMessages.clockPong:
        return true;
      default:
        return false;
    }
  }

  /// Unhooks from the room manager and cancels timers.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _cancelPending();
    _endTimer?.cancel();
    _unhook();
    roomManager.removeListener(_onRoomChanged);
  }
}
