import 'package:room_manager/sync/drift_controller.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('expectedPositionMs applies user delay', () {
    expect(expectedPositionMs(serverNow: 10000, anchorServerMs: 4000), 6000);
    expect(
      expectedPositionMs(
        serverNow: 10000,
        anchorServerMs: 4000,
        userOffsetMs: 10,
      ),
      5990,
    );
  });

  group('DriftController', () {
    test('waits for a full window before acting', () {
      final d = DriftController();
      expect(d.update(expectedMs: 0, actualMs: 500), isA<DriftNone>());
      expect(d.update(expectedMs: 0, actualMs: 500), isA<DriftNone>());
      expect(d.update(expectedMs: 0, actualMs: 500), isA<DriftSeek>());
    });

    test('deadband ignores small errors', () {
      final d = DriftController();
      for (final e in [8, -8, 5, 3]) {
        expect(
          d.update(expectedMs: 1000, actualMs: 1000 + e),
          isA<DriftNone>(),
        );
      }
    });

    test('smoothing absorbs a single coarse reading', () {
      final d = DriftController();
      d.update(expectedMs: 1000, actualMs: 1000);
      d.update(expectedMs: 2000, actualMs: 2000);
      // One reading 20 ms off does not move the median.
      expect(d.update(expectedMs: 3000, actualMs: 3020), isA<DriftNone>());
    });

    test('ahead -> slow down nudge sized to the error', () {
      final d = DriftController();
      DriftAction a = const DriftNone();
      for (var i = 0; i < 3; i++) {
        a = d.update(expectedMs: i * 1000, actualMs: i * 1000 + 20);
      }
      final n = a as DriftNudge;
      expect(n.speed, closeTo(0.98, 1e-9));
      expect(n.durationMs, 1000); // 20 ms / 0.02
      expect(d.smoothedErrorMs, isNull, reason: 'history cleared');
    });

    test('behind -> speed up nudge', () {
      final d = DriftController();
      DriftAction a = const DriftNone();
      for (var i = 0; i < 3; i++) {
        a = d.update(expectedMs: 5000, actualMs: 4970);
      }
      final n = a as DriftNudge;
      expect(n.speed, closeTo(1.02, 1e-9));
      expect(n.durationMs, 1500);
    });

    test('250 ms is still a nudge, beyond is a seek with seek cost', () {
      final d = DriftController(seekCostMs: 30);
      DriftAction a = const DriftNone();
      for (var i = 0; i < 3; i++) {
        a = d.update(expectedMs: 1000, actualMs: 1250);
      }
      expect((a as DriftNudge).speed, closeTo(0.96, 1e-9));
      expect(a.durationMs, 6250);
      for (var i = 0; i < 3; i++) {
        a = d.update(expectedMs: 1000, actualMs: 1251);
      }
      expect((a as DriftSeek).toMs, 1030);
    });

    test('without allowSeek a large error is nudged, for at most 10 s', () {
      final d = DriftController(window: 1);
      final a = d.update(expectedMs: 9000, actualMs: 4000, allowSeek: false);
      expect((a as DriftNudge).speed, closeTo(1.04, 1e-9));
      expect(a.durationMs, 10000);
    });

    test('once trimmed, only errors above the hold band are corrected', () {
      final d = DriftController(window: 1);
      d.update(expectedMs: 0, actualMs: 3); // in sync
      expect(d.update(expectedMs: 0, actualMs: 25), isA<DriftNone>());
      // Beyond it, the error is trimmed to the deadband again.
      expect(d.update(expectedMs: 0, actualMs: 26), isA<DriftNudge>());
      expect(d.update(expectedMs: 0, actualMs: 10), isA<DriftNudge>());
      expect(d.update(expectedMs: 0, actualMs: 5), isA<DriftNone>());
      d.resettle(); // e.g. the user moved the offset by 10 ms
      expect(d.update(expectedMs: 0, actualMs: 10), isA<DriftNudge>());
    });

    test('gives up trimming unsteady readings after three nudges', () {
      final d = DriftController(window: 1);
      for (final e in [20, -20, 20]) {
        expect(d.update(expectedMs: 0, actualMs: e), isA<DriftNudge>());
      }
      expect(d.update(expectedMs: 0, actualMs: -20), isA<DriftNone>());
    });

    test('thresholds are configurable', () {
      final d = DriftController(
        deadbandMs: 2,
        holdBandMs: 2,
        hardSeekMs: 10,
        window: 1,
      );
      expect(d.update(expectedMs: 0, actualMs: 2), isA<DriftNone>());
      expect(d.update(expectedMs: 0, actualMs: 5), isA<DriftNudge>());
      expect(d.update(expectedMs: 0, actualMs: -11), isA<DriftSeek>());
    });
  });

  group('PlayStartPlanner', () {
    test('future target: play early by start cost', () {
      final p = PlayStartPlanner(playStartCostMs: 40, seekCostMs: 50);
      final plan = p.plan(targetLocalMs: 2000, nowMs: 1000, startPositionMs: 0);
      expect(plan, isA<PlayAt>());
      plan as PlayAt;
      expect(plan.playAtLocalMs, 1960);
      expect(plan.positionMs, 0);
    });

    test('late join: seek ahead by lateness plus costs', () {
      final p = PlayStartPlanner(playStartCostMs: 40, seekCostMs: 50);
      final plan = p.plan(
        targetLocalMs: 1000,
        nowMs: 31000,
        startPositionMs: 0,
      );
      // Audio emerges at 31000 + 50 + 40, which is 30090 ms after target.
      expect((plan as PlayLate).positionMs, 30090);
    });

    test('too little lead to seek counts as late', () {
      final p = PlayStartPlanner(seekCostMs: 50);
      final plan = p.plan(
        targetLocalMs: 1030,
        nowMs: 1000,
        startPositionMs: 5000,
      );
      expect((plan as PlayLate).positionMs, 5020);
    });

    test('learns start cost as a moving average', () {
      final p = PlayStartPlanner(playStartCostMs: 100, smoothing: 0.5);
      p.recordPlayStartCost(40); // first replaces guess
      expect(p.playStartCostMs, 40);
      p.recordPlayStartCost(60);
      expect(p.playStartCostMs, 50);
      final plan = p.plan(targetLocalMs: 1000, nowMs: 0) as PlayAt;
      expect(plan.playAtLocalMs, 950);
    });
  });
}
