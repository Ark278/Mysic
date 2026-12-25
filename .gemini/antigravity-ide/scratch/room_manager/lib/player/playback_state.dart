/// Room-wide playback state held by the host's PlaybackHub and broadcast to
/// every device as `PLAYER_STATE`. See docs/PLAYER_PLAN.md section 2.2.
library;

import 'package:flutter/foundation.dart';

/// Message types used by the player (docs/PLAYER_PLAN.md section 2.3).
abstract final class PlayerMessages {
  static const clockPing = 'CLOCK_PING';
  static const clockPong = 'CLOCK_PONG';
  static const load = 'PLAYER_LOAD';
  static const ready = 'PLAYER_READY';
  static const play = 'PLAYER_PLAY';
  static const pause = 'PLAYER_PAUSE';
  static const seek = 'PLAYER_SEEK';
  static const state = 'PLAYER_STATE';

  /// The whole playlist, sent by the host (see PlaylistService).
  static const playlist = 'PLAYLIST_STATE';

  /// Commands only the room's controller (host user) may send.
  static const controlTypes = {load, play, pause, seek};
}

/// Where the room's playback is.
enum PlaybackStatus {
  /// No track loaded.
  idle,

  /// A track is loaded and devices are getting it ready.
  preparing,

  /// Playing: position = serverNow - anchorServerMs.
  playing,

  /// Paused at [PlaybackState.pausedAtMs].
  paused,
}

/// Immutable room playback state.
@immutable
class PlaybackState {
  /// Creates a state.
  const PlaybackState({
    this.trackHash,
    this.fileName,
    this.durationMs,
    this.status = PlaybackStatus.idle,
    this.anchorServerMs,
    this.pausedAtMs = 0,
    this.ready = const {},
  });

  /// The empty state.
  static const idle = PlaybackState();

  /// sha256 of the loaded file (shared earlier via FILE_METADATA).
  final String? trackHash;

  /// Display name of the loaded file.
  final String? fileName;

  /// Track duration, once a device has reported it.
  final int? durationMs;

  /// Current status.
  final PlaybackStatus status;

  /// Host-clock time at which track position 0 plays (only while playing).
  final int? anchorServerMs;

  /// Position to resume from while paused/preparing. While playing: the
  /// position the current anchor was set for (heard at
  /// `anchorServerMs + pausedAtMs`), so devices can start there together.
  final int pausedAtMs;

  /// userId -> whether that member has the track loaded.
  final Map<String, bool> ready;

  /// Whether a track is playing.
  bool get isPlaying => status == PlaybackStatus.playing;

  /// Whether every member in [members] is ready.
  bool allReady(Iterable<String> members) =>
      members.every((id) => ready[id] == true);

  /// Track position at server time [serverNow] (ms), ignoring user offsets.
  /// Never earlier than the position playback was anchored from.
  int positionAt(int serverNow) {
    final anchor = anchorServerMs;
    if (status != PlaybackStatus.playing || anchor == null) return pausedAtMs;
    // Before the anchored start is heard the room is still at pausedAtMs.
    final pos = serverNow - anchor;
    return pos < pausedAtMs ? pausedAtMs : pos;
  }

  /// Returns a copy with the given fields replaced. Pass `clearAnchor` to set
  /// [anchorServerMs] to null.
  PlaybackState copyWith({
    String? trackHash,
    String? fileName,
    int? durationMs,
    PlaybackStatus? status,
    int? anchorServerMs,
    bool clearAnchor = false,
    int? pausedAtMs,
    Map<String, bool>? ready,
  }) => PlaybackState(
    trackHash: trackHash ?? this.trackHash,
    fileName: fileName ?? this.fileName,
    durationMs: durationMs ?? this.durationMs,
    status: status ?? this.status,
    anchorServerMs: clearAnchor ? null : (anchorServerMs ?? this.anchorServerMs),
    pausedAtMs: pausedAtMs ?? this.pausedAtMs,
    ready: Map.unmodifiable(ready ?? this.ready),
  );

  /// JSON payload of a `PLAYER_STATE` message.
  Map<String, dynamic> toJson() => {
    'trackHash': trackHash,
    'fileName': fileName,
    'durationMs': durationMs,
    'status': status.name,
    'anchorServerMs': anchorServerMs,
    'pausedAtMs': pausedAtMs,
    'ready': ready,
  };

  /// Parses a `PLAYER_STATE` payload. Unknown statuses read as idle.
  factory PlaybackState.fromJson(Map<String, dynamic> json) {
    final readyJson = json['ready'];
    return PlaybackState(
      trackHash: json['trackHash'] as String?,
      fileName: json['fileName'] as String?,
      durationMs: (json['durationMs'] as num?)?.toInt(),
      status: PlaybackStatus.values.firstWhere(
        (s) => s.name == json['status'],
        orElse: () => PlaybackStatus.idle,
      ),
      anchorServerMs: (json['anchorServerMs'] as num?)?.toInt(),
      pausedAtMs: (json['pausedAtMs'] as num?)?.toInt() ?? 0,
      ready: Map.unmodifiable(
        readyJson is Map
            ? readyJson.map((k, v) => MapEntry(k as String, v == true))
            : const <String, bool>{},
      ),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is PlaybackState &&
      other.trackHash == trackHash &&
      other.fileName == fileName &&
      other.durationMs == durationMs &&
      other.status == status &&
      other.anchorServerMs == anchorServerMs &&
      other.pausedAtMs == pausedAtMs &&
      mapEquals(other.ready, ready);

  @override
  int get hashCode => Object.hash(
    trackHash,
    fileName,
    durationMs,
    status,
    anchorServerMs,
    pausedAtMs,
    Object.hashAllUnordered(ready.entries.map((e) => '${e.key}=${e.value}')),
  );

  @override
  String toString() =>
      'PlaybackState(${status.name}, track: $trackHash, anchor: $anchorServerMs, '
      'pausedAt: $pausedAtMs, ready: $ready)';
}
