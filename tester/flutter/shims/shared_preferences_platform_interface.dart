// Settings for package:shared_preferences, one set per phone. The web version
// would share them between all phones, since they are one site to the browser.
import 'dart:convert';
import 'dart:js_interop';

import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';
import 'package:virtual_lan/src/lan.dart';

void register() {
  SharedPreferencesStorePlatform.instance = _Store(_load('prefs'));
  SharedPreferencesAsyncPlatform.instance = _AsyncStore(_load('prefsAsync'));
}

Map<String, Object> _load(String key) {
  final json = savedByPhone(key)[''] as String?;
  if (json == null) return {};
  return (jsonDecode(json) as Map).map((k, v) {
    final value = v as List; // [type, value], as JSON has no separate double
    return MapEntry(k as String, switch (value[0]) {
      'l' => (value[1] as List).cast<String>(),
      'd' => (value[1] as num).toDouble(),
      _ => value[1] as Object,
    });
  });
}

Future<bool> _save(String key, Map<String, Object> all) async {
  vlan.save(
    key,
    jsonEncode(all.map((k, v) => MapEntry(k, [
          v is List ? 'l' : v is double && v is! int ? 'd' : '',
          v,
        ]))).toJS,
  );
  return true;
}

class _Store extends InMemorySharedPreferencesStore {
  _Store(super.data) : super.withData();

  Future<bool> _keep() async => _save('prefs', await getAllWithPrefix(''));

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    await super.setValue(valueType, key, value);
    return _keep();
  }

  @override
  Future<bool> remove(String key) async {
    await super.remove(key);
    return _keep();
  }

  @override
  Future<bool> clearWithParameters(ClearParameters parameters) async {
    await super.clearWithParameters(parameters);
    return _keep();
  }
}

base class _AsyncStore extends InMemorySharedPreferencesAsync {
  _AsyncStore(super.data) : super.withData();

  Future<bool> _keep(SharedPreferencesOptions o) async => _save(
      'prefsAsync', await getPreferences(const GetPreferencesParameters(filter: PreferencesFilters()), o));

  @override
  Future<bool> clear(ClearPreferencesParameters parameters, SharedPreferencesOptions options) async {
    await super.clear(parameters, options);
    return _keep(options);
  }

  @override
  Future<bool> setString(String key, String value, SharedPreferencesOptions options) async {
    await super.setString(key, value, options);
    return _keep(options);
  }

  @override
  Future<bool> setInt(String key, int value, SharedPreferencesOptions options) async {
    await super.setInt(key, value, options);
    return _keep(options);
  }

  @override
  Future<bool> setDouble(String key, double value, SharedPreferencesOptions options) async {
    await super.setDouble(key, value, options);
    return _keep(options);
  }

  @override
  Future<bool> setBool(String key, bool value, SharedPreferencesOptions options) async {
    await super.setBool(key, value, options);
    return _keep(options);
  }

  @override
  Future<bool> setStringList(String key, List<String> value, SharedPreferencesOptions options) async {
    await super.setStringList(key, value, options);
    return _keep(options);
  }
}
