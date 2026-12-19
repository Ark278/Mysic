import 'package:room_manager/sync/offset_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('starts at 0 and steps by 10', () async {
    final s = await OffsetStore.load();
    expect(s.offsetMs, 0);
    await s.increment();
    await s.increment();
    expect(s.offsetMs, 20);
    await s.decrement();
    expect(s.offsetMs, 10);
    await s.reset();
    expect(s.offsetMs, 0);
  });

  test('clamps to +-1000 ms', () async {
    final s = OffsetStore(initialMs: 995);
    expect(s.offsetMs, 995);
    await s.increment();
    expect(s.offsetMs, 1000);
    await s.increment();
    expect(s.offsetMs, 1000);
    await s.set(-5000);
    expect(s.offsetMs, -1000);
    expect(OffsetStore(initialMs: 4000).offsetMs, 1000);
  });

  test('notifies listeners only on change', () async {
    final s = OffsetStore();
    var n = 0;
    s.addListener(() => n++);
    await s.increment();
    await s.reset();
    await s.reset();
    expect(n, 2);
  });

  test('persists and reloads per route', () async {
    final speaker = await OffsetStore.load(routeKey: 'speaker');
    await speaker.increment();
    await speaker.increment();
    final bt = await OffsetStore.load(routeKey: 'bluetooth');
    await bt.set(-150);

    expect((await OffsetStore.load(routeKey: 'speaker')).offsetMs, 20);
    expect((await OffsetStore.load(routeKey: 'bluetooth')).offsetMs, -150);
    expect((await OffsetStore.load()).offsetMs, 0);
  });

  test('loads existing mock value and clamps it', () async {
    SharedPreferences.setMockInitialValues({
      '${OffsetStore.keyPrefix}default': 40,
      '${OffsetStore.keyPrefix}wild': 99999,
    });
    expect((await OffsetStore.load()).offsetMs, 40);
    expect((await OffsetStore.load(routeKey: 'wild')).offsetMs, 1000);
  });

  test('uses injected persistence', () async {
    final p = _MemPersistence({'${OffsetStore.keyPrefix}x': 30});
    final s = await OffsetStore.load(routeKey: 'x', persistence: p);
    expect(s.offsetMs, 30);
    await s.decrement();
    expect(p.data['${OffsetStore.keyPrefix}x'], 20);
  });
}

class _MemPersistence implements OffsetPersistence {
  final Map<String, int> data;
  _MemPersistence(this.data);

  @override
  Future<int?> read(String key) async => data[key];

  @override
  Future<void> write(String key, int value) async => data[key] = value;
}
