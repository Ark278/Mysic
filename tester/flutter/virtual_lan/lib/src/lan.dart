/// Bindings to `VLAN` (tester/lan/device.js).
library;

import 'dart:async';
import 'dart:io' as io;
import 'dart:js_interop';
import 'dart:typed_data';

@JS('VLAN')
external VLan get vlan;

extension type VLan._(JSObject _) implements JSObject {
  external JSPromise<LanInfo> get ready;
  external LanInfo get info;
  external bool? get showSemantics;
  external JSObject get saved;
  external void appError(String message, String stack);
  external void save(String key, JSAny? value);
  external set onBack(JSFunction? f);
  external JSPromise<LanListener> listen(int port, String address, JSFunction onConnection);
  external JSPromise<LanConn> connect(String host, int port, JSAny? meta);
  external JSPromise<LanPublication> publish(JSObject service);
  external JSPromise<LanBrowse> browse(String type, JSFunction onEvent);
  external JSPromise<JSObject> resolve(String name, String type);
  external JSPromise<JSArray<PickedFile>?> pickFiles(JSArray<JSString> extensions, bool multiple);
  external JSPromise<JSString?> pickFolder();
}

@JS('Array.from')
external JSArray<JSArray<JSAny?>> _entries(JSObject map);

/// What the phone kept when the app was last closed.
Map<String, Object?> savedByPhone(String prefix) => {
      for (final e in _entries(vlan.saved).toDart)
        if ((e.toDart[0]! as JSString).toDart.startsWith(prefix))
          (e.toDart[0]! as JSString).toDart.substring(prefix.length):
              e.toDart[1].isA<JSUint8Array>() ? (e.toDart[1]! as JSUint8Array).toDart : e.toDart[1].dartify(),
    };

extension type LanInfo._(JSObject _) implements JSObject {
  external String get name;
  external String? get ip;
  external String? get ssid;
  external bool get online;
}

extension type LanListener._(JSObject _) implements JSObject {
  external int get port;
  external void close();
}

extension type LanPublication._(JSObject _) implements JSObject {
  external String get name;
  external void stop();
}

extension type LanBrowse._(JSObject _) implements JSObject {
  external void stop();
}

extension type PickedFile._(JSObject _) implements JSObject {
  external String get name;
  external JSUint8Array get bytes;
}

extension type LanConn._(JSObject _) implements JSObject {
  external JSAny? get meta;
  external String get address;
  external int get remotePort;
  external int? get localPort;
  external bool get closed;
  external void listen(JSFunction onData, JSFunction onClose);
  external JSPromise<JSAny?> send(String kind, JSAny? data);
  external void close();
}

extension type _JsError._(JSObject _) implements JSObject {
  external int? get errno;
  external String? get message;
}

io.OSError osError(Object? e) {
  if (e != null) {
    try {
      final js = e as _JsError;
      if (js.errno != null) return io.OSError(js.message ?? '', js.errno!);
    } catch (_) {}
  }
  return io.OSError('$e');
}

/// A connection with Dart types. Data is either bytes or a string.
class Link {
  Link(this._conn, {this.localPort = 0});

  final LanConn _conn;
  final int localPort;

  Object? get meta => _conn.meta.dartify();
  String get remoteAddress => _conn.address;
  int get remotePort => _conn.remotePort;
  bool get closed => _conn.closed;

  void listen(void Function(String kind, Object? data) onData, void Function(io.OSError? error) onClose) {
    _conn.listen(
      ((String kind, JSAny? data) {
        onData(kind, data.isA<JSUint8Array>() ? (data as JSUint8Array).toDart : data.dartify());
      }).toJS,
      ((JSAny? error) => onClose(error == null ? null : osError(error))).toJS,
    );
  }

  /// Completes when there is room for more. Fails only if the link is dead,
  /// which [listen]'s onClose also reports.
  Future<void> send(String kind, [Object? data]) async {
    try {
      await _conn.send(kind, data is Uint8List ? _copy(data) : data.jsify()).toDart;
    } catch (e) {
      final os = osError(e);
      throw io.SocketException('Write failed', osError: os, address: null);
    }
  }

  // The caller may reuse its buffer after add() returns.
  static JSUint8Array _copy(Uint8List data) => Uint8List.fromList(data).toJS;

  void close() => _conn.close();

  static const chunk = 32 * 1024;

  /// Sends bytes in network-sized pieces, waiting for room between them.
  Future<void> sendBytes(String kind, List<int> bytes) async {
    final all = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    for (var i = 0; i < all.length; i += chunk) {
      await send(kind, Uint8List.sublistView(all, i, i + chunk > all.length ? all.length : i + chunk));
    }
  }
}
