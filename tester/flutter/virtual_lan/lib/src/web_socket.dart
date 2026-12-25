import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'http.dart';
import 'lan.dart';
import 'sink.dart';
import 'sockets.dart';

class WebSocketTransformer extends StreamTransformerBase<HttpRequest, WebSocket> {
  WebSocketTransformer({
    this.protocolSelector,
    io.CompressionOptions compression = io.CompressionOptions.compressionDefault,
    int? maxPayloadLength,
  });

  final Function(List<String> protocols)? protocolSelector;

  @override
  Stream<WebSocket> bind(Stream<HttpRequest> stream) {
    final out = StreamController<WebSocket>();
    stream.listen(
      (r) => upgrade(r, protocolSelector: protocolSelector).then(out.add, onError: out.addError),
      onError: out.addError,
      onDone: out.close,
    );
    return out.stream;
  }

  static bool isUpgradeRequest(io.HttpRequest request) => request is UpgradableRequest && request.wantsWebSocket;

  static Future<WebSocket> upgrade(
    io.HttpRequest request, {
    Function(List<String> protocols)? protocolSelector,
    io.CompressionOptions compression = io.CompressionOptions.compressionDefault,
    int? maxPayloadLength,
  }) async {
    if (!isUpgradeRequest(request)) {
      request.response.statusCode = io.HttpStatus.badRequest;
      await request.response.close();
      throw const io.WebSocketException('Invalid WebSocket upgrade request');
    }
    final offered = request.headers.value('sec-websocket-protocol')?.split(',').map((p) => p.trim()).toList();
    final protocol =
        offered == null || protocolSelector == null ? null : await protocolSelector(offered) as String?;
    final ws = WebSocket._(protocol);
    final link = (request as UpgradableRequest).takeOver(ws._frame, ws._closed);
    ws._link = link;
    link.send('head', {
      'status': 101,
      'reason': 'Switching Protocols',
      'headers': <String, List<String>>{
        if (protocol != null) 'sec-websocket-protocol': [protocol],
      },
    }).ignore();
    return ws;
  }
}

/// Message frames travel as they are: `text`, `binary`, `ping`, `pong`, `bye`.
class WebSocket extends Stream<dynamic> implements io.WebSocket {
  WebSocket._(this.protocol);

  factory WebSocket.fromUpgradedSocket(io.Socket socket,
          {String? protocol, bool? serverSide, io.CompressionOptions? compression, int? maxPayloadLength}) =>
      notSimulated('WebSocket.fromUpgradedSocket');

  static const int connecting = 0;
  static const int open = 1;
  static const int closing = 2;
  static const int closed = 3;
  static String? userAgent = 'Dart (dart:io)';

  late final Link _link;
  final StreamController<dynamic> _in = StreamController();
  final Completer<void> _done = Completer();
  Future<void> _tail = Future.value();
  Timer? _ping;
  Timer? _pong;
  Timer? _closeTimer;
  Duration? _pingInterval;
  int? _outCode;
  String? _outReason;

  static Future<WebSocket> connect(
    String url, {
    Iterable<String>? protocols,
    Map<String, dynamic>? headers,
    io.CompressionOptions compression = io.CompressionOptions.compressionDefault,
    io.HttpClient? customClient,
    int? maxPayloadLength,
  }) async {
    final uri = Uri.parse(url);
    if (uri.scheme == 'wss') {
      throw UnsupportedError('Secure WebSockets are not available in the browser tester.');
    }
    if (uri.scheme != 'ws') throw io.WebSocketException("Unsupported URL scheme '${uri.scheme}'");
    final link = await openLink(uri.host, uri.hasPort ? uri.port : 80, {'proto': 'http'},
        timeout: customClient?.connectionTimeout);
    final h = Headers();
    headers?.forEach((k, v) => h.set(k, v as Object));
    h
      ..set('host', '${uri.host}:${link.remotePort}')
      ..set('connection', 'Upgrade')
      ..set('upgrade', 'websocket')
      ..set('sec-websocket-version', '13');
    if (protocols != null) h.set('sec-websocket-protocol', protocols.join(', '));

    final upgraded = Completer<WebSocket>();
    WebSocket? ws;
    link.listen((kind, data) {
      if (ws != null) return ws!._frame(kind, data);
      if (kind != 'head' || upgraded.isCompleted) return;
      final head = data as Map;
      if ((head['status'] as num) != 101) {
        link.close();
        upgraded.completeError(io.WebSocketException("Connection to '$uri' was not upgraded to websocket"));
        return;
      }
      ws = WebSocket._(Headers(head['headers'] as Map).value('sec-websocket-protocol')).._link = link;
      upgraded.complete(ws);
    }, (error) {
      if (ws != null) return ws!._closed(error);
      if (upgraded.isCompleted) return;
      upgraded.completeError(error == null
          ? io.HttpException('Connection closed before full header was received', uri: uri)
          : io.SocketException(error.message, osError: error, port: uri.port));
    });
    link.send('head', {
      'method': 'GET',
      'path': '${uri.path.isEmpty ? '/' : uri.path}${uri.hasQuery ? '?${uri.query}' : ''}',
      'headers': h.toWire(),
    }).ignore();
    return upgraded.future;
  }

  void _frame(String kind, Object? data) {
    if (_in.isClosed) return;
    switch (kind) {
      case 'text':
        _in.add(data as String);
      case 'binary':
        _in.add(data as Uint8List);
      case 'ping':
        // dart:io answers only while someone is reading the socket.
        if (_in.hasListener && !_in.isPaused) _link.send('pong').ignore();
      case 'pong':
        _pong?.cancel();
        _schedulePing();
      case 'bye':
        final m = data as Map;
        _finish((m['code'] as num?)?.toInt() ?? io.WebSocketStatus.noStatusReceived, m['reason'] as String? ?? '');
        // Answer the close, then hang up.
        if (_outCode == null) _link.send('bye', {'code': closeCode, 'reason': closeReason}).ignore();
        _link.close();
    }
  }

  void _closed(io.OSError? error) {
    if (readyState == closed) return;
    // dart:io reports a dropped connection as an abnormal close, not an error.
    _finish(io.WebSocketStatus.abnormalClosure, '');
  }

  void _finish(int code, String reason) {
    if (readyState == closed) return;
    readyState = closed;
    closeCode = code;
    closeReason = reason;
    _ping?.cancel();
    _pong?.cancel();
    _closeTimer?.cancel();
    if (!_in.isClosed) _in.close();
    if (!_done.isCompleted) _done.complete();
  }

  @override
  int readyState = open;
  @override
  final String? protocol;
  @override
  String get extensions => '';
  @override
  int? closeCode;
  @override
  String? closeReason;

  @override
  Duration? get pingInterval => _pingInterval;
  @override
  set pingInterval(Duration? interval) {
    _pingInterval = interval;
    _pong?.cancel();
    _schedulePing();
  }

  void _schedulePing() {
    _ping?.cancel();
    final every = _pingInterval;
    if (every == null || readyState != open) return;
    _ping = Timer(every, () {
      _link.send('ping').ignore();
      _pong = Timer(every, () {
        _link.close();
        _finish(io.WebSocketStatus.goingAway, '');
      });
    });
  }

  @override
  void add(data) {
    if (data is! String && data is! List<int>) {
      throw ArgumentError('A WebSocket message must be a String or List<int>, not ${data.runtimeType}');
    }
    if (_outCode != null) throw StateError('StreamSink is closed');
    if (readyState != open) return; // the other side hung up; dart:io drops these
    final payload = data is String ? data : Uint8List.fromList(data as List<int>);
    _tail = _tail.then((_) => _link.send(data is String ? 'text' : 'binary', payload)).catchError((_) {});
  }

  @override
  void addUtf8Text(List<int> bytes) => add(utf8.decode(bytes));

  @override
  void addError(Object error, [StackTrace? stackTrace]) {
    if (!_done.isCompleted) _done.completeError(error, stackTrace);
    close(io.WebSocketStatus.internalServerError);
  }

  @override
  Future addStream(Stream stream) async {
    await for (final data in stream) {
      if (readyState != open) break;
      add(data);
      await _tail;
    }
  }

  @override
  Future close([int? code, String? reason]) {
    if (code != null && (code < 1000 || (code >= 1004 && code <= 1006) || (code > 1011 && code < 3000) || code > 4999)) {
      throw io.WebSocketException('Reserved status code $code');
    }
    if (readyState == open) {
      readyState = closing;
      _outCode = code ?? io.WebSocketStatus.noStatusReceived;
      _outReason = reason;
      _ping?.cancel();
      _pong?.cancel();
      _tail.then((_) => _link.send('bye', {'code': _outCode, 'reason': _outReason ?? ''})).ignore();
      // As in dart:io: wait 5 s for the other side to answer, then hang up.
      _closeTimer = Timer(const Duration(seconds: 5), () {
        _link.close();
        _finish(_outCode!, _outReason ?? '');
      });
    }
    return _done.future;
  }

  @override
  Future get done => _done.future;

  @override
  StreamSubscription<dynamic> listen(void Function(dynamic event)? onData,
          {Function? onError, void Function()? onDone, bool? cancelOnError}) =>
      _in.stream.listen(onData, onError: onError, onDone: onDone, cancelOnError: cancelOnError);
}
