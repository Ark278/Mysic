import 'package:room_manager/sync/offset_store.dart';
import 'package:room_manager/widgets/offset_controls.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _host(OffsetStore store) => MaterialApp(
  home: Scaffold(
    body: Center(child: OffsetControls(store: store)),
  ),
);

String? _label(WidgetTester t) =>
    t.widget<Text>(find.byKey(const Key('offset_label'))).data;

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('formatOffset', () {
    expect(formatOffset(0), '0 ms');
    expect(formatOffset(30), '+30 ms');
    expect(formatOffset(-20), '-20 ms');
  });

  testWidgets('buttons change the offset and label', (tester) async {
    final store = OffsetStore();
    await tester.pumpWidget(_host(store));

    expect(find.text('0 ms'), findsOneWidget);
    final reset = find.byKey(const Key('offset_reset'));
    expect(tester.widget<IconButton>(reset).onPressed, isNull);

    await tester.tap(find.byKey(const Key('offset_plus')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('offset_plus')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('offset_plus')));
    await tester.pump();
    expect(_label(tester), '+30 ms');
    expect(store.offsetMs, 30);
    expect(tester.widget<IconButton>(reset).onPressed, isNotNull);

    for (var i = 0; i < 5; i++) {
      await tester.tap(find.byKey(const Key('offset_minus')));
      await tester.pump();
    }
    expect(_label(tester), '-20 ms');

    await tester.tap(reset);
    await tester.pump();
    expect(find.text('0 ms'), findsOneWidget);
    expect(store.offsetMs, 0);
  });

  testWidgets('disables + at the clamp limit', (tester) async {
    final store = OffsetStore(initialMs: OffsetStore.maxMs);
    await tester.pumpWidget(_host(store));
    expect(_label(tester), '+1000 ms');
    final plus = find.byKey(const Key('offset_plus'));
    expect(tester.widget<OutlinedButton>(plus).onPressed, isNull);
  });
}
