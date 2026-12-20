/// NTP-style clock synchronisation against the room server.
///
/// Pure Dart and transport-agnostic: the caller supplies how to ask the
/// server for its time (see [ClockSync.sync]) or feeds raw samples with
/// [ClockSync.addSample]. See docs/PLAYER_PLAN.md section 2.1.
library;

/// Returns a monotonic clock in ms: a [Stopwatch] anchored to the wall-clock
/// epoch when this is called, so OS clock changes do not make it jump.
int Function() monotonicEpochClock() {
  final epoch = DateTime.now().millisecondsSinceEpoch;
  final sw = Stopwatch()..start();
  return () => epoch + sw.elapsedMilliseconds;
}

/// One ping/pong measurement.
class ClockSample {
  /// Creates a sample from a ping sent at local [t0], answered with server
  /// time [serverTs], and received back at local [t1].
  ClockSample(this.t0, this.serverTs, this.t1)
    : rttMs = t1 - t0,
      offsetMs = serverTs - (t0 + t1) / 2;

  /// Local time the ping was sent.
  final int t0;

  /// Server time stamped in the pong.
  final int serverTs;

  /// Local time the pong was received.
  final int t1;

  /// Round-trip time in ms.
  final int rttMs;

  /// Estimated `serverClock - localClock` in ms.
  final double offsetMs;
}

/// Estimates the offset between the local monotonic clock and the server
/// clock.
///
/// Samples older than [maxSampleAgeMs] are forgotten, so the estimate follows
/// slow clock drift and recovers if the network's base latency changes. From
/// the remaining samples the [keepBest] with the lowest RTT are kept and the
/// median of their offsets is used. A new sample whose RTT is more than
/// [rejectFactor] times the current best RTT (and more than
/// [minRejectSlackMs] above it) is rejected as an outlier.
class ClockSync {
  /// Creates a clock sync.
  ///
  /// [nowMs] is the local monotonic clock in ms. By default it is a
  /// [Stopwatch] anchored to the wall-clock epoch at construction, so OS clock
  /// changes do not make it jump.
  ClockSync({
    int Function()? nowMs,
    this.keepBest = 3,
    this.rejectFactor = 2.0,
    this.minRejectSlackMs = 5,
    this.maxSampleAgeMs = 60000,
  }) : nowMs = nowMs ?? monotonicEpochClock();

  /// Local monotonic clock, in ms.
  final int Function() nowMs;

  /// Number of lowest-RTT samples the offset is computed from.
  final int keepBest;

  /// Samples with RTT above `rejectFactor * bestRttMs` are rejected.
  final double rejectFactor;

  /// A sample is never rejected if its RTT is within this many ms of the
  /// best, which avoids rejecting everything when the best RTT is ~0 ms.
  final int minRejectSlackMs;

  /// Samples older than this (by local receive time) are dropped.
  final int maxSampleAgeMs;

  final List<ClockSample> _samples = [];
  double _offsetMs = 0;

  /// Whether at least one sample has been accepted.
  bool get isSynced => _samples.isNotEmpty;

  /// Current estimate of `serverClock - localClock`, in ms.
  double get offsetMs => _offsetMs;

  /// Lowest RTT among retained samples, or `null` before the first sample.
  int? get bestRttMs => _samples.isEmpty
      ? null
      : _samples.map((s) => s.rttMs).reduce((a, b) => a < b ? a : b);

  /// Current server time, estimated from the local clock.
  int serverNow() => toServer(nowMs());

  /// Converts a server timestamp to local monotonic time.
  int toLocal(int serverMs) => (serverMs - _offsetMs).round();

  /// Converts a local monotonic timestamp to server time.
  int toServer(int localMs) => (localMs + _offsetMs).round();

  /// Records a ping sent at local [t0], answered with [serverTs], received at
  /// local [t1]. Returns `false` if the sample was rejected as an outlier.
  bool addSample(int t0, int serverTs, int t1) {
    final sample = ClockSample(t0, serverTs, t1);
    if (sample.rttMs < 0) return false;
    _samples.removeWhere((s) => t1 - s.t1 > maxSampleAgeMs);
    final best = bestRttMs;
    if (best != null &&
        sample.rttMs > best * rejectFactor &&
        sample.rttMs > best + minRejectSlackMs) {
      return false;
    }
    _samples.add(sample);
    _recompute();
    return true;
  }

  /// Takes [samples] measurements [interval] apart and updates the offset.
  ///
  /// [requestServerTime] must send a ping and complete with the server
  /// timestamp from the matching pong. Use `samples: 10` on join and
  /// `samples: 3` for periodic re-sync. Failed requests are skipped.
  Future<void> sync(
    Future<int> Function() requestServerTime, {
    int samples = 10,
    Duration interval = const Duration(milliseconds: 50),
  }) async {
    for (var i = 0; i < samples; i++) {
      if (i > 0) await Future<void>.delayed(interval);
      final t0 = nowMs();
      final int ts;
      try {
        ts = await requestServerTime();
      } catch (_) {
        continue;
      }
      addSample(t0, ts, nowMs());
    }
  }

  /// Forgets all samples (e.g. after reconnecting to a different server).
  void reset() {
    _samples.clear();
    _offsetMs = 0;
  }

  void _recompute() {
    final best = [..._samples]..sort((a, b) => a.rttMs.compareTo(b.rttMs));
    final offsets = best.take(keepBest).map((s) => s.offsetMs).toList()..sort();
    final mid = offsets.length ~/ 2;
    _offsetMs = offsets.length.isOdd
        ? offsets[mid]
        : (offsets[mid - 1] + offsets[mid]) / 2;
  }
}
