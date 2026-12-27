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
/// A sample can be wrong by at most half its RTT, plus what the two clocks
/// have drifted apart since it was taken ([skewPpm]). The [keepBest] samples
/// with the smallest such uncertainty are used, and the estimate is the median
/// of their offsets. So a good sample keeps counting while the Wi-Fi is slow,
/// and the estimate (and with it the playback position every phone aims for)
/// does not move around with network delays.
///
/// A new sample whose uncertainty is more than [rejectFactor] times the best
/// one (and more than [minRejectSlackMs] above it) is rejected as an outlier.
/// A new sample that cannot agree with the kept ones is set aside; after
/// [stepSamples] such samples in a row that agree with each other, a clock has
/// jumped (a phone slept, say) and they replace the old ones.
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
    this.maxSampleAgeMs = 600000,
    this.skewPpm = 50,
    this.stepSamples = 3,
  }) : nowMs = nowMs ?? monotonicEpochClock();

  /// Local monotonic clock, in ms.
  final int Function() nowMs;

  /// Number of lowest-RTT samples the offset is computed from.
  final int keepBest;

  /// Samples with an uncertainty above `rejectFactor` times the best one are
  /// rejected.
  final double rejectFactor;

  /// A sample is never rejected if it is within this many ms of the
  /// best, which avoids rejecting everything when the best RTT is ~0 ms.
  final int minRejectSlackMs;

  /// Samples older than this (by local receive time) are dropped.
  final int maxSampleAgeMs;

  /// Assumed worst drift between two phone clocks, in parts per million.
  final double skewPpm;

  /// Samples needed to accept that a clock has jumped.
  final int stepSamples;

  final List<ClockSample> _samples = [];
  final List<ClockSample> _disagreeing = [];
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
    if (_samples.any((s) => !_agree(s, sample))) {
      _disagreeing.removeWhere((s) => !_agree(s, sample));
      _disagreeing.add(sample);
      if (_disagreeing.length < stepSamples) return false;
      _samples
        ..clear()
        ..addAll(_disagreeing);
      _disagreeing.clear();
      _recompute(t1);
      return true;
    }
    _disagreeing.clear();
    if (_samples.isNotEmpty) {
      final best = _samples
          .map((s) => _uncertaintyMs(s, t1))
          .reduce((a, b) => a < b ? a : b);
      final own = _uncertaintyMs(sample, t1);
      if (own > best * rejectFactor && own > best + minRejectSlackMs) {
        return false;
      }
    }
    _samples.add(sample);
    _recompute(t1);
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
    _disagreeing.clear();
    _offsetMs = 0;
  }

  double _uncertaintyMs(ClockSample s, int now) =>
      s.rttMs / 2 + (now - s.t1) * skewPpm / 1e6;

  /// Whether both samples can be right if neither clock jumped. The 2 ms allow
  /// for rounding to whole ms.
  bool _agree(ClockSample old, ClockSample fresh) =>
      (old.offsetMs - fresh.offsetMs).abs() <=
      _uncertaintyMs(old, fresh.t1) + fresh.rttMs / 2 + 2;

  void _recompute(int now) {
    final best = [..._samples]
      ..sort(
        (a, b) => _uncertaintyMs(a, now).compareTo(_uncertaintyMs(b, now)),
      );
    final offsets = best.take(keepBest).map((s) => s.offsetMs).toList()..sort();
    final mid = offsets.length ~/ 2;
    _offsetMs = offsets.length.isOdd
        ? offsets[mid]
        : (offsets[mid - 1] + offsets[mid]) / 2;
  }
}
