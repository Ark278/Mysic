/// Thin audio abstraction so the sync logic can be tested without a real
/// audio engine. [JustAudioBackend] is the production implementation.
library;

import 'dart:async';

import 'package:just_audio/just_audio.dart';

/// The audio operations PlaybackService needs.
abstract class AudioBackend {
  /// Loads the file at [path] (preloading it) and returns its duration, if
  /// known.
  Future<Duration?> setFilePath(String path);

  /// Duration of the loaded file, if known.
  Duration? get duration;

  /// Seeks to [position].
  Future<void> seek(Duration position);

  /// Starts playback. Returns as soon as the request has been issued; it does
  /// not wait for playback to finish.
  Future<void> play();

  /// Pauses playback.
  Future<void> pause();

  /// Sets the playback speed (1.0 = normal).
  Future<void> setSpeed(double speed);

  /// Current playback position.
  ///
  /// This is an estimate: just_audio extrapolates it from the last player
  /// event. For a moment after [play] or [seek] it moves on although nothing
  /// is audible yet, until the player reports that sound is coming out.
  Duration get position;

  /// Position updates.
  Stream<Duration> get positionStream;

  /// Whether playback is running.
  bool get playing;

  /// Whether the player is stopped for lack of data or still seeking, so that
  /// [position] says nothing about what is audible.
  bool get buffering;

  /// Releases the audio resources.
  Future<void> dispose();
}

/// [AudioBackend] backed by just_audio's [AudioPlayer]. The player is created
/// lazily on first use, so constructing this has no platform side effects.
class JustAudioBackend implements AudioBackend {
  /// Creates a backend. [playerFactory] lets callers configure the player.
  JustAudioBackend({AudioPlayer Function()? playerFactory})
    : _factory = playerFactory ?? AudioPlayer.new;

  final AudioPlayer Function() _factory;
  AudioPlayer? _player;

  AudioPlayer get _p => _player ??= _factory();

  @override
  Future<Duration?> setFilePath(String path) => _p.setFilePath(path);

  @override
  Duration? get duration => _player?.duration;

  @override
  Future<void> seek(Duration position) => _p.seek(position);

  @override
  Future<void> play() async {
    // AudioPlayer.play() completes only when playback stops; don't wait.
    unawaited(_p.play());
  }

  @override
  Future<void> pause() => _p.pause();

  @override
  Future<void> setSpeed(double speed) => _p.setSpeed(speed);

  @override
  Duration get position => _player?.position ?? Duration.zero;

  @override
  Stream<Duration> get positionStream => _p.positionStream;

  @override
  bool get playing => _player?.playing ?? false;

  @override
  bool get buffering => switch (_player?.processingState) {
    ProcessingState.loading || ProcessingState.buffering => true,
    _ => false,
  };

  @override
  Future<void> dispose() async {
    final p = _player;
    _player = null;
    await p?.dispose();
  }
}
