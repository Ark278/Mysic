// Serves a built tester on this computer: dart tester/serve.dart [folder] [port]
import 'dart:io';

const types = {
  'html': 'text/html; charset=utf-8',
  'js': 'text/javascript; charset=utf-8',
  'json': 'application/json',
  'wasm': 'application/wasm',
  'mp3': 'audio/mpeg',
  'png': 'image/png',
};

Future<void> main(List<String> args) async {
  final root = Directory(args.isNotEmpty ? args[0] : '${File.fromUri(Platform.script).parent.path}/dist').absolute;
  if (!File('${root.path}/index.html').existsSync()) {
    stderr.writeln('Nothing built in ${root.path} yet. Run build.dart first.');
    exitCode = 1;
    return;
  }
  final port = args.length > 1 ? int.parse(args[1]) : 8080;
  final HttpServer server;
  try {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
  } on SocketException {
    stderr.writeln('Port $port is in use. Try another: dart serve.dart ${root.path} ${port + 1}');
    exitCode = 1;
    return;
  }
  stdout.writeln('Open http://localhost:${server.port}   (Ctrl+C stops it)');
  server.listen((request) => answer(request, root));
}

Future<void> answer(HttpRequest request, Directory root) async {
  final response = request.response;
  try {
    final parts = request.uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (request.uri.path.endsWith('/')) parts.add('index.html');
    final file = File([root.path, ...parts].join('/'));
    if (parts.any((p) => p == '..' || p.contains('/') || p.contains('\\')) || !file.existsSync()) {
      response.statusCode = HttpStatus.notFound;
    } else {
      response.headers.set('content-type', types[parts.last.split('.').last] ?? 'application/octet-stream');
      response.headers.set('cache-control', 'no-cache');
      await response.addStream(file.openRead());
    }
    await response.close();
  } catch (_) {
    // The browser went away.
  }
}
