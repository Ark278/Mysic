import 'package:room_manager/sync/clock_sync.dart';
import 'package:flutter_test/flutter_test.dart';

/// Fake network: local clock [now], server clock = now + [trueOffset].
class FakeNet {
  FakeNet(this.trueOffset);
  int trueOffset;
  int now = 1000000;

  /// Simulates one ping with the given one-way latencies.
  Future<int> Function() ping(List<(int up, int down)> legs) {
    var i = 0;
    return () async {
      final (up, down) = legs[i++ % legs.length];
      now += up;
      final ts = now + trueOffset;
      now += down;
      return ts;
    };
  }
}

void main() {
  test('offset is exact with symmetric latency', () {
    final c = ClockSync(nowMs: () => 0);
    expect(c.isSynced, isFalse);
    // Server is 500 ms ahead; 10 ms each way.
    expect(c.addSample(100, 610, 120), isTrue);
    expect(c.isSynced, isTrue);
    expect(c.offsetMs, 500);
    expect(c.bestRttMs, 20);
  });

  test('sync() converges with jitter and picks lowest-RTT samples', () async {
    final net = FakeNet(-123456);
    final c = ClockSync(nowMs: () => net.now);
    await c.sync(
      net.ping([(20, 25), (3, 3), (40, 10), (4, 4), (2, 2), (15, 30)]),
      samples: 10,
      interval: Duration.zero,
    );
    expect(c.bestRttMs, 4);
    expect(c.offsetMs, closeTo(-123456, 1));
    expect(c.serverNow(), net.now - 123456);
    expect(c.toLocal(c.serverNow()), net.now);
  });

  test('asymmetric latency error is bounded by half the asymmetry', () async {
    final net = FakeNet(5000);
    final c = ClockSync(nowMs: () => net.now);
    // Uplink 2 ms slower than downlink.
    await c.sync(net.ping([(4, 2)]), samples: 5, interval: Duration.zero);
    expect((c.offsetMs - 5000).abs(), lessThanOrEqualTo(1));
  });

  test('rejects RTT outliers above 2x best', () {
    var now = 0;
    final c = ClockSync(nowMs: () => now);
    expect(c.addSample(0, 1005, 10), isTrue); // rtt 10, offset 1000
    expect(c.addSample(100, 1190, 200), isFalse); // rtt 100, rejected
    expect(c.offsetMs, 1000);
    expect(c.addSample(300, 1309, 318), isTrue); // rtt 18 <= 20
  });

  test('does not reject everything when best RTT is ~0', () {
    final c = ClockSync(nowMs: () => 0);
    expect(c.addSample(0, 100, 0), isTrue);
    expect(c.addSample(10, 112, 14), isTrue); // within slack
  });

  test('median of best three resists a single bad offset', () {
    final c = ClockSync(nowMs: () => 0);
    c.addSample(0, 1002, 4); // offset 1000
    c.addSample(10, 1012, 14); // offset 1000
    c.addSample(20, 1042, 24); // offset 1020 (asymmetric fluke)
    expect(c.offsetMs, 1000);
  });

  test('a good sample is kept while the network is slow', () {
    final c = ClockSync(nowMs: () => 0);
    c.addSample(0, 502, 4); // offset 500
    // For minutes only slow, lopsided pings: up to 40 ms off.
    for (var t = 15000; t <= 300000; t += 15000) {
      c.addSample(t, t + 500 + 80, t + 80);
    }
    expect(c.offsetMs, 500);
  });

  test('follows a clock jump after three samples that agree', () {
    final c = ClockSync(nowMs: () => 0);
    c.addSample(0, 502, 4); // offset 500
    expect(c.addSample(1000, 10002, 1004), isFalse); // offset 9000
    expect(c.offsetMs, 500);
    c.addSample(1050, 10052, 1054);
    expect(c.addSample(1100, 10102, 1104), isTrue);
    expect(c.offsetMs, 9000);
  });

  test('old samples age out so a latency increase is accepted', () {
    final c = ClockSync(nowMs: () => 0, maxSampleAgeMs: 1000);
    c.addSample(0, 502, 4); // rtt 4
    expect(c.addSample(100, 640, 180), isFalse); // rtt 80 rejected
    expect(c.addSample(2000, 2540, 2080), isTrue); // first aged out
    expect(c.bestRttMs, 80);
    expect(c.offsetMs, 500);
  });

  test('late join: re-sync follows clock drift', () async {
    final net = FakeNet(700);
    final c = ClockSync(nowMs: () => net.now, maxSampleAgeMs: 10000);
    await c.sync(net.ping([(3, 3)]), samples: 10, interval: Duration.zero);
    expect(c.offsetMs, 700);
    net.now += 20000; // much later, server clock drifted by 2 ms
    net.trueOffset = 702;
    await c.sync(net.ping([(3, 3)]), samples: 3, interval: Duration.zero);
    expect(c.offsetMs, 702);
  });

  test('failed requests are skipped', () async {
    final net = FakeNet(10);
    final c = ClockSync(nowMs: () => net.now);
    var n = 0;
    final ok = net.ping([(1, 1)]);
    await c.sync(
      () {
        if ((n++).isEven) throw StateError('timeout');
        return ok();
      },
      samples: 4,
      interval: Duration.zero,
    );
    expect(c.isSynced, isTrue);
    expect(c.offsetMs, 10);
  });

  test('default clock is monotonic and near wall time', () {
    final c = ClockSync();
    final a = c.nowMs();
    expect((a - DateTime.now().millisecondsSinceEpoch).abs(), lessThan(1000));
    expect(c.nowMs(), greaterThanOrEqualTo(a));
  });
}
