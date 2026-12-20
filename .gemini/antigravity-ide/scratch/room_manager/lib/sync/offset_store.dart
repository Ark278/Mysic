import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Where an [OffsetStore] keeps its value. Kept tiny so tests can swap it.
abstract class OffsetPersistence {
  Future<int?> read(String key);
  Future<void> write(String key, int value);
}

/// [OffsetPersistence] backed by `shared_preferences`.
/// In tests use `SharedPreferences.setMockInitialValues({...})`.
class SharedPrefsOffsetPersistence implements OffsetPersistence {
  const SharedPrefsOffsetPersistence();

  @override
  Future<int?> read(String key) async =>
      (await SharedPreferences.getInstance()).getInt(key);

  @override
  Future<void> write(String key, int value) async =>
      (await SharedPreferences.getInstance()).setInt(key, value);
}

/// Local, per-device manual playback offset ("delay adder") in milliseconds.
///
/// Positive values make this device play later. The value is never sent to
/// other devices. Each output route (speaker, bluetooth, ...) keeps its own
/// value via [routeKey].
class OffsetStore extends ChangeNotifier {
  static const int step = 10;
  static const int maxMs = 1000;
  static const String keyPrefix = 'sync_offset_ms.';

  final String routeKey;
  final OffsetPersistence _persistence;
  int _offsetMs;

  OffsetStore({
    this.routeKey = 'default',
    int initialMs = 0,
    OffsetPersistence persistence = const SharedPrefsOffsetPersistence(),
  }) : _persistence = persistence,
       _offsetMs = _clamp(initialMs);

  /// Creates a store with the persisted value for [routeKey] (0 if none).
  static Future<OffsetStore> load({
    String routeKey = 'default',
    OffsetPersistence persistence = const SharedPrefsOffsetPersistence(),
  }) async {
    final saved = await persistence.read('$keyPrefix$routeKey');
    return OffsetStore(
      routeKey: routeKey,
      initialMs: saved ?? 0,
      persistence: persistence,
    );
  }

  int get offsetMs => _offsetMs;
  String get storageKey => '$keyPrefix$routeKey';

  Future<void> increment() => set(_offsetMs + step);
  Future<void> decrement() => set(_offsetMs - step);
  Future<void> reset() => set(0);

  /// Sets the offset (clamped to ±[maxMs]), notifies, and persists it.
  Future<void> set(int ms) async {
    final v = _clamp(ms);
    if (v == _offsetMs) return;
    _offsetMs = v;
    notifyListeners();
    await _persistence.write(storageKey, v);
  }

  static int _clamp(int ms) => ms.clamp(-maxMs, maxMs);
}
