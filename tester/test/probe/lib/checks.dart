// The same checks must pass on real dart:io and in the tester:
//   dart tester/test/probe/bin/real.dart
//   dart tester/build.dart --app tester/test/probe --out /tmp/probe   (then open it and read the app log)
import 'dart:async';
import 'dart:convert';
import 'dart:io';

final lo = InternetAddress.loopbackIPv4;

Future<String> thrown(FutureOr<void> Function() f) async {
  try {
    await f();
    return 'nothing';
  } catch (e) {
    return e is StateError ? 'StateError' : e is WebSocketException ? 'WebSocketException' : e is HttpException ? 'HttpException' : e is SocketException ? 'SocketException ${e.osError?.errorCode}' : '$e';
  }
}

Future<(HttpServer, Uri)> serve(FutureOr<void> Function(HttpRequest) f) async {
  final s = await HttpServer.bind(lo, 0);
  s.listen(f);
  return (s, Uri.parse('http://127.0.0.1:${s.port}/'));
}

final Map<String, (Object, Future<Object?> Function())> checks = {
  'closing a socket still lets the answer arrive': ('reply to hello', () async {
    final s = await ServerSocket.bind(lo, 0);
    s.listen((c) async {
      c.write('reply to ${await utf8.decodeStream(c)}');
      await c.close();
    });
    final c = await Socket.connect('127.0.0.1', s.port);
    c.write('hello');
    await c.close();
    final r = await utf8.decodeStream(c);
    await s.close();
    return r;
  }),
  'a big echo is complete': (3000000, () async {
    final s = await ServerSocket.bind(lo, 0);
    s.listen((c) => c.addStream(c).then((_) => c.close()));
    final c = await Socket.connect('127.0.0.1', s.port);
    final got = c.fold<int>(0, (n, d) => n + d.length);
    for (var i = 0; i < 30; i++) {
      c.add(List.filled(100000, i));
    }
    await c.flush();
    await c.close();
    return got;
  }),
  'POST with a body': ('POST /a?b=c 6 héllo', () async {
    final (s, u) = await serve((r) async {
      final body = await utf8.decodeStream(r);
      r.response.write('${r.method} ${r.uri} ${r.contentLength} $body');
      await r.response.close();
    });
    final q = await HttpClient().postUrl(u.resolve('/a?b=c'));
    q.headers.contentType = ContentType('text', 'plain', charset: 'utf-8');
    q.contentLength = utf8.encode('héllo').length;
    q.write('héllo');
    final r = await utf8.decodeStream(await q.close());
    await s.close();
    return r;
  }),
  'text is Latin-1 unless a charset is named': (5, () async {
    final (s, u) = await serve((r) async {
      final n = await r.fold<int>(0, (n, d) => n + d.length);
      r.response.write(n);
      await r.response.close();
    });
    final q = await HttpClient().postUrl(u);
    q.write('héllo');
    final r = await utf8.decodeStream(await q.close());
    await s.close();
    return r;
  }),
  'a zero deadline cuts a download': ('HttpException', () async {
    final (s, u) = await serve((r) async {
      r.response.contentLength = 50000000;
      Timer(const Duration(milliseconds: 100), () => r.response.deadline = Duration.zero);
      Stream<List<int>> slow() async* {
        while (true) {
          yield List.filled(1000, 1);
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      }

      await r.response.addStream(slow().take(200)).catchError((_) {});
    });
    final r = await thrown(() async => (await (await HttpClient().getUrl(u)).close()).drain<void>());
    await s.close(force: true);
    return r;
  }),
  'writing to a client that left is not an error': ('nothing', () async {
    final done = Completer<String>();
    final (s, u) = await serve((r) async {
      r.response.bufferOutput = false;
      done.complete(await thrown(() => r.response.addStream(
          Stream.periodic(const Duration(milliseconds: 20), (_) => List.filled(1000, 1)).take(40))));
    });
    final client = HttpClient();
    final r = await (await client.getUrl(u)).close();
    await r.listen((_) {}).cancel();
    client.close(force: true);
    final e = await done.future;
    await s.close(force: true);
    return e;
  }),
  'headers and status lock once sent': ('HttpException StateError', () async {
    final done = Completer<String>();
    final (s, u) = await serve((r) async {
      r.response.write('x');
      await r.response.flush();
      final a = await thrown(() => r.response.headers.set('a', 'b'));
      final b = await thrown(() => r.response.statusCode = 500);
      await r.response.close();
      done.complete('$a $b');
    });
    await (await (await HttpClient().getUrl(u)).close()).drain<void>();
    await s.close();
    return done.future;
  }),
  'WebSocket talk and close': ('[hi, [1, 2]] 4001 bye', () async {
    final (s, u) = await serve((r) async {
      final w = await WebSocketTransformer.upgrade(r);
      w.listen(w.add);
    });
    final w = await WebSocket.connect('ws://127.0.0.1:${u.port}/');
    final got = <Object?>[];
    final gone = Completer<void>();
    w.listen((m) {
      got.add(m);
      if (got.length == 2) w.close(4001, 'bye').then((_) => gone.complete());
    });
    w.add('hi');
    w.add([1, 2]);
    await gone.future;
    await Future<void>.delayed(const Duration(milliseconds: 100)); // the code follows a moment later
    await s.close(force: true);
    return '$got ${w.closeCode} ${w.closeReason}';
  }),
  'WebSocket misuse throws': ('WebSocketException StateError', () async {
    final (s, u) = await serve((r) async => (await WebSocketTransformer.upgrade(r)).listen((_) {}));
    final w = await WebSocket.connect('ws://127.0.0.1:${u.port}/');
    w.listen((_) {});
    final a = await thrown(() => w.close(1005));
    final closing = w.close();
    final b = await thrown(() => w.add('late'));
    await closing;
    await s.close(force: true);
    return '$a $b';
  }),
  'WebSocketTransformer on a stream': ('pong', () async {
    final s = await HttpServer.bind(lo, 0);
    s.transform(WebSocketTransformer()).listen((w) => w.listen((_) => w.add('pong')));
    final w = await WebSocket.connect('ws://127.0.0.1:${s.port}/');
    w.add('ping');
    final r = await w.first;
    await s.close(force: true);
    return r;
  }),
  'a silent WebSocket peer is dropped after the ping interval': (true, () async {
    final (s, u) = await serve((r) async => WebSocketTransformer.upgrade(r)); // never listens
    final w = await WebSocket.connect('ws://127.0.0.1:${u.port}/');
    w.pingInterval = const Duration(milliseconds: 200);
    final t = Stopwatch()..start();
    await w.drain<void>().timeout(const Duration(seconds: 3));
    await s.close(force: true);
    return w.closeCode == 1001 && t.elapsedMilliseconds < 1500;
  }),
  'refused and in use': ('SocketException 111 SocketException -1', () async {
    final s = await ServerSocket.bind(lo, 0);
    final b = await thrown(() => ServerSocket.bind(lo, s.port));
    await s.close();
    final a = await thrown(() => Socket.connect('127.0.0.1', s.port));
    return '$a $b';
  }),
  'files': ('ab 2 [b.txt] true false', () async {
    final d = await Directory.systemTemp.createTemp('probe');
    final sink = File('${d.path}/a.txt').openWrite()..write('a');
    await sink.flush();
    sink.write('b');
    await sink.close();
    final f = await File('${d.path}/a.txt').rename('${d.path}/b.txt');
    final names = await d.list().map((e) => e.path.split('/').last).toList();
    final missing = await thrown(() => File('${d.path}/a.txt').readAsString());
    final r = '${await f.readAsString()} ${f.lengthSync()} $names ${missing.contains('No such file')}';
    await d.delete(recursive: true);
    return '$r ${d.existsSync()}';
  }),
};

Future<int> main() async {
  var failed = 0;
  for (final MapEntry(key: name, value: (want, run)) in checks.entries) {
    Object? got;
    try {
      got = await run().timeout(const Duration(seconds: 8));
    } catch (e) {
      got = 'threw $e';
    }
    if ('$got' != '$want') failed++;
    print('$got' == '$want' ? 'PASS $name' : 'FAIL $name: wanted $want, got $got');
  }
  print('PROBE DONE, $failed failed');
  return failed;
}
