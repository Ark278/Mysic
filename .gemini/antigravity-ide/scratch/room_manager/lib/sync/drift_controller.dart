/// Pure decision logic for starting playback on time and keeping it in sync.
///
/// No audio or transport code lives here; the player wiring (task E) feeds in
/// timestamps and applies the returned actions. See docs/PLAYER_PLAN.md
/// sections 2.4 and 2.5.
///
/// Offset convention: a positive `userOffsetMs` delays this device, i.e. its
/// audio comes out later and its expected track position is lower.
library;

/// Track position (ms) this device should be at right now.
///
/// [serverNow] is the current server time, [anchorServerMs] the server time
/// at which position 0 plays, and [userOffsetMs] the device's manual delay.
int expectedPositionMs({
  required int serverNow,
  required int anchorServerMs,
  int userOffsetMs = 0,
}) => serverNow - anchorServerMs - userOffsetMs;

/// What the player should do to correct drift.
sealed class DriftAction {
  const DriftAction();
}

/// In sync; do nothing.
class DriftNone extends DriftAction {
  /// Creates a no-op action.
  const DriftNone();
}

/// Play at [speed] for [durationMs], then return to 1.0.
class DriftNudge extends DriftAction {
  /// Creates a nudge.
  const DriftNudge(this.speed, this.durationMs);

  /// Temporary playback speed, e.g. 0.98 or 1.02.
  final double speed;

  /// How long to hold [speed] before going back to 1.0.
  final int durationMs;

  @override
  String toString() => 'DriftNudge($speed, ${durationMs}ms)';
}

/// Seek to [toMs] immediately.
class DriftSeek extends DriftAction {
  /// Creates a seek.
  const DriftSeek(this.toMs);

  /// Target track position in ms.
  final int toMs;

  @override
  String toString() => 'DriftSeek($toMs)';
}

/// Decides how to correct the gap between expected and actual position.
///
/// Call [update] about once a second while playing. The error is averaged
/// over the last [window] readings, and no action is taken until the window
/// is full. After a nudge or seek the history is cleared, because readings
/// taken during a correction no longer describe the steady state.
class DriftController {
  /// Creates a controller. Defaults follow the plan: 8 ms deadband, 60 ms
  /// hard-seek threshold, 2% speed nudge, 3-reading window.
  DriftController({
    this.deadbandMs = 8,
    this.hardSeekMs = 60,
    this.nudgeRate = 0.02,
    this.window = 3,
    this.seekCostMs = 0,
  }) : assert(window > 0),
       assert(nudgeRate > 0 && nudgeRate < 1);

  /// Errors with magnitude at or below this are ignored.
  final int deadbandMs;

  /// Errors with magnitude above this trigger a seek instead of a nudge.
  final int hardSeekMs;

  /// Fractional speed change used for nudges.
  final double nudgeRate;

  /// Number of readings averaged.
  final int window;

  /// Time a seek takes to take effect; added to seek targets.
  int seekCostMs;

  final List<int> _errors = [];

  /// Averaged `actual - expected` error in ms, or `null` with no readings.
  double? get smoothedErrorMs =>
      _errors.isEmpty ? null : _errors.reduce((a, b) => a + b) / _errors.length;

  /// Feeds one reading taken at the same instant and returns the action.
  DriftAction update({required int expectedMs, required int actualMs}) {
    _errors.add(actualMs - expectedMs);
    if (_errors.length > window) _errors.removeAt(0);
    if (_errors.length < window) return const DriftNone();

    final err = smoothedErrorMs!;
    final magnitude = err.abs();
    if (magnitude <= deadbandMs) return const DriftNone();

    reset();
    if (magnitude > hardSeekMs) return DriftSeek(expectedMs + seekCostMs);
    // Ahead (err > 0) -> slow down; behind -> speed up. At rate r, holding
    // the speed for t ms shifts the position by r * t ms.
    final speed = err > 0 ? 1 - nudgeRate : 1 + nudgeRate;
    return DriftNudge(speed, (magnitude / nudgeRate).round());
  }

  /// Clears the reading history (call after any seek, pause or track change).
  void reset() => _errors.clear();
}

/// How to start playback; see [PlayStartPlanner.plan].
sealed class PlayStartPlan {
  const PlayStartPlan();
}

/// Seek to [positionMs] now, wait until local time [playAtLocalMs], then
/// call `play()`.
class PlayAt extends PlayStartPlan {
  /// Creates an on-time start.
  const PlayAt({required this.playAtLocalMs, required this.positionMs});

  /// Local monotonic time at which to call `play()`.
  final int playAtLocalMs;

  /// Track position to seek to before waiting.
  final int positionMs;

  @override
  String toString() => 'PlayAt(at: $playAtLocalMs, pos: $positionMs)';
}

/// Too late to start on time: seek to [positionMs] and play immediately.
class PlayLate extends PlayStartPlan {
  /// Creates a late start.
  const PlayLate({required this.positionMs});

  /// Track position to seek to (already compensated for seek and start cost).
  final int positionMs;

  @override
  String toString() => 'PlayLate(pos: $positionMs)';
}

/// Plans when to call `play()` so audio comes out at a target local time.
///
/// Learns [playStartCostMs], the delay between calling `play()` and the
/// position starting to move, as an exponential moving average of measured
/// costs fed in through [recordPlayStartCost].
class PlayStartPlanner {
  /// Creates a planner with initial cost guesses.
  PlayStartPlanner({
    double playStartCostMs = 0,
    this.seekCostMs = 0,
    this.smoothing = 0.3,
  }) : _playStartCostMs = playStartCostMs;

  /// Time a seek needs before playback can start from the new position.
  int seekCostMs;

  /// Weight of a new measurement in the moving average (0..1].
  final double smoothing;

  double _playStartCostMs;
  bool _measured = false;

  /// Current estimate of the `play()` start-up delay, in ms.
  double get playStartCostMs => _playStartCostMs;

  /// Records a measured `play()` start-up delay. The first measurement
  /// replaces the initial guess; later ones are blended in.
  void recordPlayStartCost(int ms) {
    _playStartCostMs = _measured
        ? _playStartCostMs + smoothing * (ms - _playStartCostMs)
        : ms.toDouble();
    _measured = true;
  }

  /// Plans a start so that track position [startPositionMs] is heard at
  /// local time [targetLocalMs], given the current local time [nowMs].
  ///
  /// If there is not enough time to seek and still call `play()` early by
  /// [playStartCostMs], returns [PlayLate] with a position that accounts for
  /// how late we are plus the seek and start-up costs.
  PlayStartPlan plan({
    required int targetLocalMs,
    required int nowMs,
    int startPositionMs = 0,
  }) {
    final cost = _playStartCostMs.round();
    final playAt = targetLocalMs - cost;
    if (playAt - nowMs >= seekCostMs) {
      return PlayAt(playAtLocalMs: playAt, positionMs: startPositionMs);
    }
    final audibleAt = nowMs + seekCostMs + cost;
    return PlayLate(positionMs: startPositionMs + audibleAt - targetLocalMs);
  }
}
