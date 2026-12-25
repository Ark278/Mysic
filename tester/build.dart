// Builds the browser tester for a Flutter app. The app itself is not changed:
// a copy is adapted and compiled.
//
//   dart tester/build.dart --app path/to/app [--out tester/dist] [--name "My app"]
//
// Needs only the Flutter SDK. No Android SDK, no Android Studio, no phone.
import 'dart:convert';
import 'dart:io';

const plugins = ['bonsoir', 'file_picker', 'path_provider', 'just_audio'];
const skip = {'.dart_tool', '.git', '.idea', 'build', 'android', 'ios', 'linux', 'macos', 'windows', 'web', 'test', 'integration_test'};

Future<void> main(List<String> args) async {
  String? option(String name) {
    final i = args.indexOf('--$name');
    return i >= 0 && i + 1 < args.length ? args[i + 1] : null;
  }

  final here = File.fromUri(Platform.script).parent.path;
  final app = Directory(option('app') ?? '.').absolute;
  final out = Directory(option('out') ?? '$here/dist').absolute;
  final pubspecFile = File('${app.path}/pubspec.yaml');
  if (!pubspecFile.existsSync() || !File('${app.path}/lib/main.dart').existsSync()) {
    fail('No Flutter app in ${app.path}. Point --app at the folder that holds pubspec.yaml.');
  }
  if (out.existsSync() && out.listSync().isNotEmpty && !File('${out.path}/lan/hub.js').existsSync()) {
    fail('${out.path} holds something else. Choose another folder for --out.');
  }

  final pubspec = pubspecFile.readAsStringSync().replaceAll('\r\n', '\n');
  final package = RegExp(r'''^name:\s*["']?(\w+)''', multiLine: true).firstMatch(pubspec)!.group(1)!;
  final name = option('name') ?? package;
  final work = Directory.systemTemp.createTempSync('phone_tester_');
  try {
    copyDir(app, Directory('${work.path}/app'), skip: skip);
    copyDir(Directory('$here/flutter/virtual_lan'), Directory('${work.path}/virtual_lan'), skip: skip);
    final copy = '${work.path}/app';

    final rewritten = useVirtualIo(Directory('$copy/lib'));
    stdout.writeln('Adapted $rewritten file(s) that use dart:io.');

    final sdk = flutterRoot();
    final fonts = Directory('$copy/_tester_fonts')..createSync();
    for (final f in ['Regular', 'Medium', 'Bold']) {
      File('$sdk/bin/cache/artifacts/material_fonts/Roboto-$f.ttf').copySync('${fonts.path}/Roboto-$f.ttf');
    }
    File('$copy/pubspec.yaml').writeAsStringSync(adaptPubspec(pubspec));

    await flutter(['pub', 'get'], copy);
    final config = jsonDecode(File('$copy/.dart_tool/package_config.json').readAsStringSync()) as Map;
    final packages = {for (final p in config['packages'] as List) p['name'] as String};
    final used = plugins.where(packages.contains).toList();
    stdout.writeln('Simulated plugins: ${used.isEmpty ? 'none needed' : used.join(', ')}.');

    final tester = Directory('$copy/lib/_tester')..createSync();
    for (final p in used) {
      File('$here/flutter/shims/$p.dart').copySync('${tester.path}/$p.dart');
    }
    File('${tester.path}/main.dart').writeAsStringSync(entryPoint(package, used));
    Directory('$copy/web').createSync();
    File('$here/flutter/phone.html').copySync('$copy/web/index.html');

    await flutter([
      'build', 'web', '--release', '--no-web-resources-cdn', '-t', 'lib/_tester/main.dart', //
    ], copy);

    if (out.existsSync()) out.deleteSync(recursive: true);
    copyDir(Directory('$copy/build/web'), Directory('${out.path}/phone'));
    prune(Directory('${out.path}/phone'));
    copyDir(Directory('$here/lan'), Directory('${out.path}/lan'));
    copyDir(Directory('$here/page'), out);
    final page = File('${out.path}/index.html');
    page.writeAsStringSync(page.readAsStringSync().replaceAll('{{APP}}', const HtmlEscape().convert(name)));
    final samples = [
      for (final f in Directory('${out.path}/samples').listSync().whereType<File>()) f.uri.pathSegments.last,
    ]..sort();
    File('${out.path}/phone/samples.js').writeAsStringSync('window.VLAN_SAMPLES = ${jsonEncode([
          for (final s in samples) {'name': s, 'url': '../samples/${Uri.encodeComponent(s)}'},
        ])};\n');
    stdout.writeln('Done: ${out.path}');
    stdout.writeln('To try it here:  dart $here/serve.dart ${out.path}');
  } finally {
    work.deleteSync(recursive: true);
  }
}

Never fail(String message) {
  stderr.writeln(message);
  exit(1);
}

/// Points every `dart:io` import in the app at the simulated one.
int useVirtualIo(Directory lib) {
  final pattern = RegExp(r'''^(\s*(?:import|export)\s+)(["'])dart:io\2''', multiLine: true);
  final conditional = RegExp(r'''(if\s*\(\s*dart\.library\.)io(\s*\))''');
  var count = 0;
  for (final f in lib.listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
    final source = f.readAsStringSync();
    final adapted = source
        .replaceAllMapped(pattern, (m) => "${m[1]}'package:virtual_lan/io.dart'")
        // An app that switches on dart:io should take its phone branch here.
        .replaceAllMapped(conditional, (m) => '${m[1]}js_interop${m[2]}');
    if (adapted != source) {
      f.writeAsStringSync(adapted);
      count++;
    }
  }
  return count;
}

String adaptPubspec(String source) {
  var s = source.replaceFirst(
      RegExp(r'^dependencies:[^\S\n]*\n', multiLine: true), 'dependencies:\n  virtual_lan:\n    path: ../virtual_lan\n');
  if (!s.contains('flutter_web_plugins:')) {
    s = s.replaceFirst('  virtual_lan:\n', '  flutter_web_plugins:\n    sdk: flutter\n  virtual_lan:\n');
  }
  // Without this the engine downloads Roboto from Google at every start.
  const roboto = '    - family: Roboto\n      fonts:\n'
      '        - asset: _tester_fonts/Roboto-Regular.ttf\n'
      '        - asset: _tester_fonts/Roboto-Medium.ttf\n          weight: 500\n'
      '        - asset: _tester_fonts/Roboto-Bold.ttf\n          weight: 700\n';
  final fonts = RegExp(r'^  fonts:[^\S\n]*\n', multiLine: true);
  if (fonts.hasMatch(s)) return s.replaceFirst(fonts, '  fonts:\n$roboto');
  final section = RegExp(r'^flutter:[^\S\n]*\n', multiLine: true);
  if (section.hasMatch(s)) return s.replaceFirst(section, 'flutter:\n  fonts:\n$roboto');
  return '$s\nflutter:\n  fonts:\n$roboto';
}

String entryPoint(String package, List<String> used) => '''
import 'dart:async';
import 'dart:js_interop';

import 'package:flutter/widgets.dart';
import 'package:flutter_web_plugins/url_strategy.dart';
import 'package:virtual_lan/src/lan.dart';
import 'package:$package/main.dart' as app;
${[for (final p in used) "import '$p.dart' as $p;"].join('\n')}

Future<void> main() async {
  setUrlStrategy(null);
  await vlan.ready.toDart;
${[for (final p in used) '  $p.register();'].join('\n')}
  // The Android back button.
  // ignore: invalid_use_of_protected_member
  vlan.onBack = (() => unawaited(WidgetsBinding.instance.handlePopRoute())).toJS;
  app.main();
}
''';

void prune(Directory web) {
  for (final e in web.listSync(recursive: true).whereType<File>()) {
    final p = e.path.replaceAll('\\', '/');
    if (p.contains('/canvaskit/') && (p.contains('skwasm') || p.contains('wimp') || p.endsWith('.symbols')) || p.endsWith('flutter_service_worker.js')) {
      e.deleteSync();
    }
  }
}

void copyDir(Directory from, Directory to, {Set<String> skip = const {}}) {
  to.createSync(recursive: true);
  for (final e in from.listSync(followLinks: false)) {
    final name = e.uri.pathSegments.lastWhere((s) => s.isNotEmpty);
    if (skip.contains(name)) continue;
    if (e is Directory) copyDir(e, Directory('${to.path}/$name'));
    if (e is File) e.copySync('${to.path}/$name');
  }
}

String get _flutter => Platform.isWindows ? 'flutter.bat' : 'flutter';

String flutterRoot() {
  final r = Process.runSync(_flutter, ['--version', '--machine'], runInShell: Platform.isWindows);
  final text = r.stdout as String;
  if (r.exitCode != 0 || !text.contains('{')) fail('Flutter was not found. Install it and try again.\n${r.stderr}');
  return (jsonDecode(text.substring(text.indexOf('{'), text.lastIndexOf('}') + 1)) as Map)['flutterRoot'] as String;
}

Future<void> flutter(List<String> args, String dir) async {
  final p = await Process.start(_flutter, args,
      workingDirectory: dir, mode: ProcessStartMode.inheritStdio, runInShell: Platform.isWindows);
  if (await p.exitCode != 0) fail('flutter ${args.first} failed; see above.');
}
