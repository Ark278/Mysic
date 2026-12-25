import 'dart:async';
import 'dart:io' as io;
import 'dart:js_interop';
import 'dart:typed_data';

import 'lan.dart';
import 'sink.dart';

class InternetAddress implements io.InterfaceAddress {
  InternetAddress._(this.address, this.type, [String? host]) : host = host ?? address;

  factory InternetAddress(String address, {io.InternetAddressType? type}) =>
      tryParse(address) ?? (throw ArgumentError('Invalid internet address $address'));

  static final InternetAddress loopbackIPv4 = InternetAddress._('127.0.0.1', io.InternetAddressType.IPv4, 'localhost');
  static final InternetAddress loopbackIPv6 = InternetAddress._('::1', io.InternetAddressType.IPv6, 'localhost');
  static final InternetAddress anyIPv4 = InternetAddress._('0.0.0.0', io.InternetAddressType.IPv4);
  static final InternetAddress anyIPv6 = InternetAddress._('::', io.InternetAddressType.IPv6);

  static InternetAddress? tryParse(String address) {
    try {
      Uri.parseIPv4Address(address);
      return InternetAddress._(address, io.InternetAddressType.IPv4);
    } on FormatException {
      try {
        Uri.parseIPv6Address(address);
        return InternetAddress._(address, io.InternetAddressType.IPv6);
      } on FormatException {
        return null;
      }
    }
  }

  static Future<List<InternetAddress>> lookup(String host,
      {io.InternetAddressType type = io.InternetAddressType.any}) async {
    if (host == 'localhost') return [loopbackIPv4];
    final parsed = tryParse(host);
    if (parsed != null) return [parsed];
    throw io.SocketException("Failed host lookup: '$host'",
        osError: const io.OSError('No address associated with hostname', 7));
  }

  @override
  final String address;
  @override
  final String host;
  @override
  final io.InternetAddressType type;

  @override
  Uint8List get rawAddress => Uint8List.fromList(
      type == io.InternetAddressType.IPv4 ? Uri.parseIPv4Address(address) : Uri.parseIPv6Address(address));

  @override
  bool get isLoopback => address.startsWith('127.') || address == '::1';
  @override
  bool get isLinkLocal => address.startsWith('169.254.') || address.toLowerCase().startsWith('fe80:');
  @override
  bool get isMulticast => type == io.InternetAddressType.IPv4 ? rawAddress[0] ~/ 16 == 14 : rawAddress[0] == 0xff;
  @override
  int get prefixLength => isLoopback ? 8 : 24;
  @override
  io.InternetAddress? get broadcast =>
      isLoopback ? null : InternetAddress('${address.substring(0, address.lastIndexOf('.'))}.255');

  @override
  Future<io.InternetAddress> reverse() async => this;

  @override
  bool operator ==(Object other) => other is io.InternetAddress && other.address == address;
  @override
  int get hashCode => address.hashCode;
  @override
  String toString() => "InternetAddress('$address', ${type.name})";

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class NetworkInterface implements io.NetworkInterface {
  NetworkInterface._(this.name, this.index, String address) : addresses = [InternetAddress(address)];

  @override
  final String name;
  @override
  final int index;
  @override
  final List<InternetAddress> addresses;

  static bool get listSupported => true;

  static Future<List<NetworkInterface>> list({
    bool includeLoopback = false,
    bool includeLinkLocal = false,
    io.InternetAddressType type = io.InternetAddressType.any,
  }) async {
    if (type == io.InternetAddressType.IPv6) return [];
    final ip = vlan.info.ip;
    return [
      if (includeLoopback) NetworkInterface._('lo', 1, '127.0.0.1'),
      if (ip != null) NetworkInterface._('wlan0', 2, ip),
    ];
  }

  @override
  String toString() => "NetworkInterface('$name', $addresses)";
}

String hostOf(Object host) => host is io.InternetAddress ? host.address : '$host';

Future<Link> openLink(Object host, int port, Map<String, Object?> meta, {Duration? timeout}) async {
  final name = hostOf(host);
  io.SocketException failed(String message, [io.OSError? os]) =>
      io.SocketException(message, osError: os, address: InternetAddress.tryParse(name), port: port);
  Future<Link> open() async {
    try {
      final conn = await vlan.connect(name, port, meta.jsify()).toDart;
      return Link(conn, localPort: conn.localPort ?? 0);
    } catch (e) {
      final os = osError(e);
      throw failed(os.errorCode == 7 ? "Failed host lookup: '$name'" : 'Connection failed', os);
    }
  }

  final opening = open();
  if (timeout == null) return opening;
  return opening.timeout(timeout, onTimeout: () {
    opening.then((l) => l.close()).ignore();
    throw failed('Connection timed out, host: $name, port: $port');
  });
}

/// Binds a port and hands over each connection, for ServerSocket and HttpServer.
class Listener {
  Listener._(this._js, this.address);

  final LanListener _js;
  final InternetAddress address;
  int get port => _js.port;
  void close() => _js.close();

  static Future<Listener> bind(Object address, int port, void Function(Link) onLink) async {
    final name = hostOf(address);
    final addr = name == 'localhost' ? InternetAddress.loopbackIPv4 : InternetAddress(name);
    try {
      late final LanListener js;
      js = await vlan.listen(port, name, ((LanConn c) => onLink(Link(c, localPort: js.port))).toJS).toDart;
      return Listener._(js, addr);
    } catch (e) {
      var os = osError(e);
      if (os.errorCode == 98) {
        // The port is taken by this same app, which dart:io notices itself.
        os = const io.OSError('The shared flag to bind() needs to be `true` if binding multiple times '
            'on the same (address, port) combination.');
      }
      throw io.SocketException('Failed to create server socket', osError: os, address: addr, port: port);
    }
  }
}

class Socket extends Stream<Uint8List> with SinkBase implements io.Socket {
  Socket._(this._link) {
    done.ignore();
    _link.listen((kind, data) {
      if (kind == 'bytes' && !_in.isClosed) _in.add(data as Uint8List);
      if (kind == 'eof') {
        _theyFinished = true;
        if (!_in.isClosed) _in.close();
        if (_weFinished) _link.close();
      }
    }, (error) {
      if (_in.isClosed && _weFinished) return;
      if (error != null) {
        final e = io.SocketException(error.message, osError: error, address: remoteAddress, port: remotePort);
        if (!_in.isClosed) _in.addError(e);
        sinkFail(e);
      } else {
        sinkFinish();
      }
      if (!_in.isClosed) _in.close();
    });
  }

  factory Socket.fromLink(Link link) => Socket._(link);

  final Link _link;
  final StreamController<Uint8List> _in = StreamController();
  bool _weFinished = false;
  bool _theyFinished = false;

  static Future<io.ConnectionTask<Socket>> startConnect(host, int port, {sourceAddress, int sourcePort = 0}) async {
    var cancelled = false;
    final socket = connect(host, port).then((s) {
      if (!cancelled) return s;
      s.destroy();
      throw const io.SocketException('Connection attempt cancelled');
    });
    return io.ConnectionTask.fromSocket(socket, () => cancelled = true);
  }

  static Future<Socket> connect(host, int port, {sourceAddress, int sourcePort = 0, Duration? timeout}) async =>
      Socket._(await openLink(host as Object, port, {'proto': 'tcp'}, timeout: timeout));

  @override
  Future<void> sinkWrite(Uint8List data) => _link.sendBytes('bytes', data);

  @override
  Future<void> sinkClose() async {
    // As with TCP, this ends sending only: the other side can still answer.
    _weFinished = true;
    await _link.send('eof');
    if (_theyFinished) _link.close();
  }

  @override
  void destroy() {
    _link.close();
    sinkFinish();
    if (!_in.isClosed) _in.close();
  }

  @override
  StreamSubscription<Uint8List> listen(void Function(Uint8List event)? onData,
          {Function? onError, void Function()? onDone, bool? cancelOnError}) =>
      _in.stream.listen(onData, onError: onError, onDone: onDone, cancelOnError: cancelOnError);

  @override
  int get port => _link.localPort;
  @override
  int get remotePort => _link.remotePort;
  @override
  InternetAddress get address => InternetAddress(vlan.info.ip ?? '127.0.0.1');
  @override
  InternetAddress get remoteAddress => InternetAddress(_link.remoteAddress);
  @override
  bool setOption(io.SocketOption option, bool enabled) => true;
  @override
  Uint8List getRawOption(io.RawSocketOption option) => notSimulated('Raw socket options');
  @override
  void setRawOption(io.RawSocketOption option) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class ServerSocket extends Stream<Socket> {
  ServerSocket._();

  late final Listener _listener;
  final StreamController<Socket> _in = StreamController();

  static Future<ServerSocket> bind(address, int port,
      {int backlog = 0, bool v6Only = false, bool shared = false}) async {
    final server = ServerSocket._();
    server._listener = await Listener.bind(address as Object, port, (link) => server._in.add(Socket._(link)));
    return server;
  }

  int get port => _listener.port;
  InternetAddress get address => _listener.address;

  Future<ServerSocket> close() async {
    _listener.close();
    if (!_in.isClosed) unawaited(_in.close());
    return this;
  }

  @override
  StreamSubscription<Socket> listen(void Function(Socket event)? onData,
          {Function? onError, void Function()? onDone, bool? cancelOnError}) =>
      _in.stream.listen(onData, onError: onError, onDone: onDone, cancelOnError: cancelOnError);
}
