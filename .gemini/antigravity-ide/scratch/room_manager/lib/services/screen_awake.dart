import 'package:flutter/services.dart';

/// Keeps the phone's screen on. Android cuts the network of an app whose
/// phone goes to sleep, which drops the connection between host and guests.
class ScreenAwake {
  static const MethodChannel _channel = MethodChannel('mysic/screen');

  static Future<void> set(bool on) async {
    try {
      await _channel.invokeMethod<void>('keepOn', on);
    } on MissingPluginException {
      // Only implemented on Android.
    }
  }
}
