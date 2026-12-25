/// HTTP between virtual phones. A request is one connection: the client sends
/// a head, body pieces and an end, and the server answers the same way.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'lan.dart';
import 'sink.dart';
import 'sockets.dart';

class Headers implements io.HttpHeaders {
  Headers([Map<Object?, Object?>? wire]) {
    wire?.forEach((k, v) => _values['$k'] = [for (final x in v as List) '$x']);
  }

  final Map<String, List<String>> _values = {};
  bool _sent = false;

  /// The headers as sent. From here on they cannot change.
  Map<String, List<String>> toWire() {
    _sent = true;
    return _values;
  }

  void _check() {
    if (_sent) throw const io.HttpException('HTTP headers are not mutable');
  }

  static String _text(Object v) => v is DateTime ? io.HttpDate.format(v) : '$v';

  @override
  List<String>? operator [](String name) => _values[name.toLowerCase()];

  @override
  String? value(String name) {
    final v = this[name];
    if (v == null || v.isEmpty) return null;
    if (v.length > 1) throw io.HttpException('More than one value for header $name');
    return v.single;
  }

  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {
    _check();
    (_values[name.toLowerCase()] ??= []).addAll(value is Iterable ? value.map((v) => _text(v as Object)) : [_text(value)]);
  }

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    removeAll(name);
    add(name, value);
  }

  void _setOrRemove(String name, Object? value) => value == null ? removeAll(name) : set(name, value);

  @override
  void remove(String name, Object value) {
    final list = this[name];
    list?.remove(_text(value));
    if (list != null && list.isEmpty) removeAll(name);
  }

  @override
  void removeAll(String name) {
    _check();
    _values.remove(name.toLowerCase());
  }

  @override
  void forEach(void Function(String name, List<String> values) action) => _values.forEach(action);

  @override
  void noFolding(String name) {}

  @override
  void clear() {
    _check();
    _values.clear();
  }

  @override
  int get contentLength => int.tryParse(value('content-length') ?? '') ?? -1;
  @override
  set contentLength(int n) => _setOrRemove('content-length', n < 0 ? null : n);

  @override
  io.ContentType? get contentType {
    final v = value('content-type');
    return v == null ? null : io.ContentType.parse(v);
  }

  @override
  set contentType(io.ContentType? v) => _setOrRemove('content-type', v);

  DateTime? _date(String name) {
    final v = value(name);
    try {
      return v == null ? null : io.HttpDate.parse(v);
    } on Exception {
      return null;
    }
  }

  @override
  DateTime? get date => _date('date');
  @override
  set date(DateTime? v) => _setOrRemove('date', v);
  @override
  DateTime? get expires => _date('expires');
  @override
  set expires(DateTime? v) => _setOrRemove('expires', v);
  @override
  DateTime? get ifModifiedSince => _date('if-modified-since');
  @override
  set ifModifiedSince(DateTime? v) => _setOrRemove('if-modified-since', v);

  @override
  String? get host => value('host')?.split(':').first;
  @override
  set host(String? v) => _setOrRemove('host', v == null ? null : (port == null ? v : '$v:$port'));
  @override
  int? get port => int.tryParse(value('host')?.split(':').elementAtOrNull(1) ?? '');
  @override
  set port(int? v) => _setOrRemove('host', host == null ? null : (v == null ? host : '$host:$v'));

  @override
  bool persistentConnection = true;
  @override
  bool chunkedTransferEncoding = false;

  @override
  String toString() => _values.entries.map((e) => '${e.key}: ${e.value.join(', ')}\n').join();
}

List<io.Cookie> _cookies(Headers h, String name) => [
      for (final line in h[name] ?? const <String>[])
        if (name == 'set-cookie')
          io.Cookie.fromSetCookieValue(line)
        else
          for (final part in line.split(';'))
            if (part.contains('='))
              io.Cookie(part.substring(0, part.indexOf('=')).trim(), part.substring(part.indexOf('=') + 1).trim()),
    ];

// These two repeat dart:io's interfaces with this library's InternetAddress, so
// that an app can store the address in a variable of that type.
abstract interface class HttpConnectionInfo implements io.HttpConnectionInfo {
  @override
  InternetAddress get remoteAddress;
}

abstract interface class HttpRequest implements io.HttpRequest {
  @override
  HttpConnectionInfo? get connectionInfo;
}

class _ConnectionInfo implements HttpConnectionInfo {
  _ConnectionInfo(Link link)
      : remoteAddress = InternetAddress(link.remoteAddress),
        remotePort = link.remotePort,
        localPort = link.localPort;
  @override
  final InternetAddress remoteAddress;
  @override
  final int remotePort;
  @override
  final int localPort;
}

io.HttpException _cutOff(Uri uri) =>
    io.HttpException('Connection closed while receiving data', uri: uri);

// ---- server ---------------------------------------------------------------

class HttpServer extends Stream<HttpRequest> {
  HttpServer._();

  late final Listener _listener;
  final StreamController<HttpRequest> _in = StreamController();
  final Set<Link> _active = {};

  static Future<HttpServer> bind(address, int port,
      {int backlog = 0, bool v6Only = false, bool shared = false}) async {
    final server = HttpServer._();
    server._listener = await Listener.bind(address as Object, port, server._accept);
    return server;
  }

  static Future<HttpServer> bindSecure(address, int port, io.SecurityContext context,
          {int backlog = 0, bool v6Only = false, bool requestClientCertificate = false, bool shared = false}) =>
      notSimulated('HTTPS servers');

  void _accept(Link link) {
    if (_in.isClosed) return link.close();
    _active.add(link);
    _Request? request;
    // A connection that never sends a head, such as a reachability probe, is
    // simply held until the other side closes it.
    link.listen((kind, data) {
      if (request != null) return request!.onFrame(kind, data);
      if (kind != 'head') return;
      if (_in.isClosed) return link.close();
      request = _Request(link, data as Map, () => _active.remove(link));
      request!.response.headers.set('content-type', 'text/plain; charset=utf-8');
      defaultResponseHeaders.forEach((k, v) => request!.response.headers.set(k, v));
      _in.add(request!);
    }, (error) {
      _active.remove(link);
      request?.onClosed(error);
    });
  }

  final Headers defaultResponseHeaders = Headers();
  String? serverHeader;
  bool autoCompress = false;
  Duration? idleTimeout = const Duration(seconds: 120);
  set sessionTimeout(int timeout) {}
  int get port => _listener.port;
  InternetAddress get address => _listener.address;

  io.HttpConnectionsInfo connectionsInfo() => io.HttpConnectionsInfo()
    ..total = _active.length
    ..active = _active.length;

  /// As in dart:io, upgraded WebSockets are not the server's to close.
  Future close({bool force = false}) async {
    _listener.close();
    if (force) {
      for (final link in _active.toList()) {
        link.close();
      }
      _active.clear();
    }
    if (!_in.isClosed) unawaited(_in.close());
  }

  @override
  StreamSubscription<HttpRequest> listen(void Function(HttpRequest event)? onData,
          {Function? onError, void Function()? onDone, bool? cancelOnError}) =>
      _in.stream.listen(onData, onError: onError, onDone: onDone, cancelOnError: cancelOnError);
}

class _Request extends Stream<Uint8List> implements UpgradableRequest {
  _Request(this.link, Map meta, this._release)
      : method = meta['method'] as String,
        uri = Uri.parse(meta['path'] as String),
        headers = Headers(meta['headers'] as Map) {
    response = _Response(link, _release);
  }

  void onFrame(String kind, Object? data) {
    if (_upgraded != null) return _upgraded!(kind, data);
    if (_in.isClosed) return;
    if (kind == 'bytes') _in.add(data as Uint8List);
    if (kind == 'end') _in.close();
  }

  void onClosed(io.OSError? error) {
    _closed = true;
    if (_upgraded != null) return _upgradedClosed!(error);
    if (!_in.isClosed) {
      _in.addError(_cutOff(uri));
      _in.close();
    }
    response.lost();
  }

  final Link link;
  final void Function() _release;
  final StreamController<Uint8List> _in = StreamController();
  void Function(String, Object?)? _upgraded;
  void Function(io.OSError?)? _upgradedClosed;
  bool _closed = false;

  @override
  bool get wantsWebSocket => headers.value('upgrade')?.toLowerCase() == 'websocket';

  @override
  Link takeOver(void Function(String, Object?) onData, void Function(io.OSError?) onClose) {
    _upgraded = onData;
    _upgradedClosed = onClose;
    _release();
    if (_closed) scheduleMicrotask(() => onClose(null));
    return link;
  }

  @override
  final String method;
  @override
  final Uri uri;
  @override
  final Headers headers;
  @override
  late final _Response response;

  @override
  Uri get requestedUri => Uri.parse('http://${headers.value('host') ?? '${link.remoteAddress}:${link.localPort}'}').resolveUri(uri);
  @override
  int get contentLength => headers.contentLength;
  @override
  bool get persistentConnection => headers.persistentConnection;
  @override
  String get protocolVersion => '1.1';
  @override
  List<io.Cookie> get cookies => _cookies(headers, 'cookie');
  @override
  io.X509Certificate? get certificate => null;
  @override
  io.HttpSession get session => notSimulated('HTTP sessions');
  @override
  late final HttpConnectionInfo connectionInfo = _ConnectionInfo(link);

  @override
  StreamSubscription<Uint8List> listen(void Function(Uint8List event)? onData,
          {Function? onError, void Function()? onDone, bool? cancelOnError}) =>
      _in.stream.listen(onData, onError: onError, onDone: onDone, cancelOnError: cancelOnError);
}

/// What WebSocketTransformer needs from a request.
abstract interface class UpgradableRequest implements HttpRequest {
  bool get wantsWebSocket;
  Link takeOver(void Function(String, Object?) onData, void Function(io.OSError?) onClose);
}

/// Checks a body against the declared Content-Length, as dart:io does.
mixin _Body on SinkBase {
  Link get link;
  Uri? get bodyUri;
  Headers get headers;
  int _sent = 0;
  bool _headSent = false;

  void sendHead();

  /// As in dart:io: Latin-1, unless the content type names a charset.
  @override
  Encoding get encoding => Encoding.getByName(headers.contentType?.charset ?? 'iso-8859-1') ?? latin1;

  Future<void> _head() async {
    if (_headSent) return;
    _headSent = true;
    sendHead();
  }

  @override
  Future<void> sinkWrite(Uint8List data) async {
    await _head();
    _sent += data.length;
    final want = headers.contentLength;
    if (want >= 0 && _sent > want) {
      link.close();
      throw io.HttpException('Content size exceeds specified contentLength. $_sent bytes written while expected $want.',
          uri: bodyUri);
    }
    await link.sendBytes('bytes', data);
  }

  Future<void> finishBody() async {
    if (!_headSent && headers.contentLength < 0) headers.contentLength = 0;
    await _head();
    final want = headers.contentLength;
    if (want >= 0 && _sent < want) {
      link.close();
      throw io.HttpException('Content size below specified contentLength. $_sent bytes written but expected $want.',
          uri: bodyUri);
    }
    await link.send('end');
  }
}

class _Response with SinkBase, _Body implements io.HttpResponse {
  _Response(this.link, this._release);

  @override
  final Link link;
  final void Function() _release;
  @override
  Uri? get bodyUri => null;
  @override
  final Headers headers = Headers();
  int _status = io.HttpStatus.ok;
  @override
  int get statusCode => _status;
  @override
  set statusCode(int code) {
    if (_headSent) throw StateError('Header already sent');
    _status = code;
  }

  String? _reason;
  @override
  String get reasonPhrase => _reason ?? _reasons[statusCode] ?? 'Status $statusCode';
  @override
  set reasonPhrase(String v) => _reason = v;
  @override
  bool persistentConnection = true;
  Duration? _deadline;
  Timer? _cut;
  @override
  Duration? get deadline => _deadline;
  @override
  set deadline(Duration? d) {
    _cut?.cancel();
    _deadline = d;
    if (d != null && !_gone) _cut = Timer(d, link.close);
  }

  bool _gone = false;
  @override
  bool bufferOutput = true;
  @override
  int get contentLength => headers.contentLength;
  @override
  set contentLength(int n) => headers.contentLength = n;
  @override
  final List<io.Cookie> cookies = [];

  @override
  void sendHead() {
    for (final c in cookies) {
      headers.add('set-cookie', '$c');
    }
    link.send('head', {'status': statusCode, 'reason': reasonPhrase, 'headers': headers.toWire()}).ignore();
  }

  @override
  Future<void> sinkWrite(Uint8List data) => _quietly(() => super.sinkWrite(data));

  @override
  Future<void> sinkClose() async {
    await _quietly(finishBody);
    _cut?.cancel();
    // The client closes the connection once it has read the body.
    _release();
  }

  /// As in dart:io, writing to a client that has gone away is not an error.
  Future<void> _quietly(Future<void> Function() step) async {
    if (_gone) return;
    try {
      await step();
    } on io.SocketException {
      _gone = true;
    }
  }

  void lost() {
    _gone = true;
    _cut?.cancel();
    sinkDone();
  }

  @override
  Future redirect(Uri location, {int status = io.HttpStatus.movedTemporarily}) {
    statusCode = status;
    headers.set('location', '$location');
    return close();
  }

  @override
  Future<io.Socket> detachSocket({bool writeHeaders = true}) => notSimulated('detachSocket');
  @override
  late final HttpConnectionInfo connectionInfo = _ConnectionInfo(link);
}

const _reasons = {
  200: 'OK',
  201: 'Created',
  204: 'No Content',
  206: 'Partial Content',
  301: 'Moved Permanently',
  302: 'Found',
  304: 'Not Modified',
  400: 'Bad Request',
  401: 'Unauthorized',
  403: 'Forbidden',
  404: 'Not Found',
  405: 'Method Not Allowed',
  416: 'Requested Range Not Satisfiable',
  500: 'Internal Server Error',
  503: 'Service Unavailable',
};

// ---- client ---------------------------------------------------------------

class HttpClient implements io.HttpClient {
  HttpClient({io.SecurityContext? context});

  bool _closed = false;
  final Set<_ClientRequest> _open = {};

  @override
  Duration idleTimeout = const Duration(seconds: 15);
  @override
  Duration? connectionTimeout;
  @override
  int? maxConnectionsPerHost;
  @override
  bool autoUncompress = true;
  @override
  String? userAgent = 'Dart (dart:io)';

  @override
  Future<io.HttpClientRequest> openUrl(String method, Uri url) async {
    if (_closed) throw StateError('Client is closed');
    if (url.scheme == 'https') notSimulated('HTTPS between phones');
    if (url.scheme != 'http' || url.host.isEmpty) throw ArgumentError('Unsupported URL $url');
    final link = await openLink(url.host, url.port, {'proto': 'http'}, timeout: connectionTimeout);
    final request = _ClientRequest(this, method.toUpperCase(), url, link);
    request.headers.set('host', url.hasPort ? '${url.host}:${url.port}' : url.host);
    if (userAgent != null) request.headers.set('user-agent', userAgent!);
    _open.add(request);
    return request;
  }

  @override
  void close({bool force = false}) {
    _closed = true;
    if (force) {
      for (final r in _open.toList()) {
        r.abort(const io.HttpException('Connection closed before full header was received'));
      }
    }
  }

  @override
  Future<io.HttpClientRequest> open(String method, String host, int port, String path) =>
      openUrl(method, Uri.parse('http://$host:$port').resolve(path));
  @override
  Future<io.HttpClientRequest> get(String h, int p, String path) => open('GET', h, p, path);
  @override
  Future<io.HttpClientRequest> post(String h, int p, String path) => open('POST', h, p, path);
  @override
  Future<io.HttpClientRequest> put(String h, int p, String path) => open('PUT', h, p, path);
  @override
  Future<io.HttpClientRequest> delete(String h, int p, String path) => open('DELETE', h, p, path);
  @override
  Future<io.HttpClientRequest> patch(String h, int p, String path) => open('PATCH', h, p, path);
  @override
  Future<io.HttpClientRequest> head(String h, int p, String path) => open('HEAD', h, p, path);
  @override
  Future<io.HttpClientRequest> getUrl(Uri url) => openUrl('GET', url);
  @override
  Future<io.HttpClientRequest> postUrl(Uri url) => openUrl('POST', url);
  @override
  Future<io.HttpClientRequest> putUrl(Uri url) => openUrl('PUT', url);
  @override
  Future<io.HttpClientRequest> deleteUrl(Uri url) => openUrl('DELETE', url);
  @override
  Future<io.HttpClientRequest> patchUrl(Uri url) => openUrl('PATCH', url);
  @override
  Future<io.HttpClientRequest> headUrl(Uri url) => openUrl('HEAD', url);

  // Settings with no meaning on a plain local network are accepted and ignored.
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      invocation.isSetter ? null : notSimulated('HttpClient.${invocation.memberName}');
}

class _ClientRequest with SinkBase, _Body implements io.HttpClientRequest {
  _ClientRequest(this._client, this.method, this.uri, this.link) {
    _response.future.ignore();
    link.listen((kind, data) {
      if (kind == 'head') {
        _reply = _ClientResponse(this, data as Map);
        if (!_response.isCompleted) _response.complete(_reply);
      } else {
        _reply?._frame(kind, data);
        if (kind == 'end') _finish();
      }
    }, (error) {
      _client._open.remove(this);
      final e = error == null
          ? io.HttpException('Connection closed before full header was received', uri: uri)
          : io.SocketException(error.message, osError: error, port: uri.port);
      if (!_response.isCompleted) _response.completeError(e);
      _reply?._lost(error == null ? _cutOff(uri) : e);
    });
  }

  final HttpClient _client;
  @override
  final Link link;
  final Completer<io.HttpClientResponse> _response = Completer();
  _ClientResponse? _reply;

  void _finish() {
    _client._open.remove(this);
    link.close();
  }

  @override
  final String method;
  @override
  final Uri uri;
  @override
  Uri get bodyUri => uri;
  @override
  final Headers headers = Headers();
  @override
  bool persistentConnection = true;
  @override
  bool followRedirects = true;
  @override
  int maxRedirects = 5;
  @override
  bool bufferOutput = true;
  @override
  int get contentLength => headers.contentLength;
  @override
  set contentLength(int n) => headers.contentLength = n;
  @override
  final List<io.Cookie> cookies = [];
  @override
  late final HttpConnectionInfo connectionInfo = _ConnectionInfo(link);

  @override
  void sendHead() {
    if (cookies.isNotEmpty) headers.set('cookie', cookies.map((c) => '${c.name}=${c.value}').join('; '));
    link.send('head', {
      'method': method,
      'path': '${uri.path.isEmpty ? '/' : uri.path}${uri.hasQuery ? '?${uri.query}' : ''}',
      'headers': headers.toWire(),
    }).ignore();
  }

  @override
  Future<void> sinkClose() => finishBody();

  @override
  Future<io.HttpClientResponse> get done => _response.future;

  @override
  Future<io.HttpClientResponse> close() async {
    await super.close();
    var response = await _response.future;
    final seen = <io.RedirectInfo>[];
    while (followRedirects && response.isRedirect && (method == 'GET' || method == 'HEAD' || response.statusCode == 303)) {
      if (seen.length >= maxRedirects) throw io.RedirectException('Redirect limit exceeded', seen);
      response = await response.redirect();
      seen.addAll(response.redirects);
    }
    return response;
  }

  @override
  void abort([Object? exception, StackTrace? stackTrace]) {
    final e = exception ?? io.HttpException('Request has been aborted', uri: uri);
    if (!_response.isCompleted) _response.completeError(e, stackTrace);
    _reply?._lost(e);
    sinkFail(e, stackTrace);
    _finish();
  }
}

class _Redirect implements io.RedirectInfo {
  _Redirect(this.statusCode, this.method, this.location);
  @override
  final int statusCode;
  @override
  final String method;
  @override
  final Uri location;
}

class _ClientResponse extends Stream<List<int>> implements io.HttpClientResponse {
  _ClientResponse(this._request, Map head)
      : statusCode = (head['status'] as num).toInt(),
        reasonPhrase = head['reason'] as String,
        headers = Headers(head['headers'] as Map);

  final _ClientRequest _request;
  late final StreamController<List<int>> _in = StreamController(onCancel: _request._finish);

  void _frame(String kind, Object? data) {
    if (_in.isClosed) return;
    if (kind == 'bytes') _in.add(data as Uint8List);
    if (kind == 'end') _in.close();
  }

  void _lost(Object error) {
    if (_in.isClosed) return;
    _in.addError(error);
    _in.close();
  }

  @override
  final int statusCode;
  @override
  final String reasonPhrase;
  @override
  final Headers headers;
  @override
  final List<io.RedirectInfo> redirects = [];
  @override
  int get contentLength => headers.contentLength;
  @override
  bool get persistentConnection => headers.persistentConnection;
  @override
  bool get isRedirect => const {301, 302, 303, 307, 308}.contains(statusCode) && headers['location'] != null;
  @override
  io.HttpClientResponseCompressionState get compressionState => io.HttpClientResponseCompressionState.notCompressed;
  @override
  List<io.Cookie> get cookies => _cookies(headers, 'set-cookie');
  @override
  io.X509Certificate? get certificate => null;
  @override
  io.HttpConnectionInfo get connectionInfo => _request.connectionInfo;
  @override
  Future<io.Socket> detachSocket() => notSimulated('detachSocket');

  @override
  Future<io.HttpClientResponse> redirect([String? method, Uri? url, bool? followLoops]) async {
    final to = url ?? _request.uri.resolve(headers.value('location')!);
    final verb = method ?? (_request.method == 'HEAD' ? 'HEAD' : 'GET');
    _request._finish();
    final next = await _request._client.openUrl(verb, to);
    next.followRedirects = false;
    final response = await next.close() as _ClientResponse;
    response.redirects.add(_Redirect(statusCode, verb, to));
    return response;
  }

  @override
  StreamSubscription<List<int>> listen(void Function(List<int> event)? onData,
          {Function? onError, void Function()? onDone, bool? cancelOnError}) =>
      _in.stream.listen(onData, onError: onError, onDone: onDone, cancelOnError: cancelOnError);
}
