// Builds the browser tester for a Flutter app. The app itself is not changed:
// a copy is adapted and compiled.
//
//   dart tester/build.dart --app path/to/app [--out tester/dist] [--name "My app"]
//
// Needs only the Flutter SDK. No Android SDK, no Android Studio, no phone.
import 'dart:convert';
import 'dart:io';

const plugins = ['bonsoir', 'file_picker', 'path_provider', 'just_audio', 'shared_preferences_platform_interface'];
const skip = {'.dart_tool', '.git', '.idea', 'build', 'android', 'ios', 'linux', 'macos', 'windows', 'web', 'test', 'integration_test'};

/// Marks a folder as a finished build, so that a later build may replace it.
const marker = '.phone-tester-build';

class Problem implements Exception {
  Problem(this.message);
  final String message;
}

Future<void> main(List<String> args) async {
  try {
    await build(args);
  } on Problem catch (p) {
    stderr.writeln(p.message);
    exitCode = 1;
  }
}

Future<void> build(List<String> args) async {
  const usage = 'Usage: dart build.dart --app path/to/app [--out folder] [--name "My app"]';
  for (var i = 0; i < args.length; i += 2) {
    if (!const {'--app', '--out', '--name'}.contains(args[i]) || i + 1 == args.length) fail(usage);
  }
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
  if (out.existsSync()) {
    final target = out.resolveSymbolicLinksSync();
    for (final source in [here, app.path]) {
      if ('${Directory(source).resolveSymbolicLinksSync()}${Platform.pathSeparator}'.startsWith('$target${Platform.pathSeparator}')) {
        fail('--out would replace the folder that holds $source. Choose another one.');
      }
    }
    if (out.listSync().isNotEmpty && !File('${out.path}/$marker').existsSync()) {
      fail('${out.path} holds something else. Choose another folder for --out.');
    }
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
    File('$copy/pubspec.yaml').writeAsStringSync(adaptPubspec(pubspec, app.path));

    await flutter(['pub', 'get'], copy);
    final config = jsonDecode(File('$copy/.dart_tool/package_config.json').readAsStringSync()) as Map;
    final packages = {for (final p in config['packages'] as List) p['name'] as String};
    final used = plugins.where(packages.contains).toList();
    stdout.writeln('Simulated plugins: ${used.isEmpty ? 'none needed' : used.join(', ')}.');
    warnAbout(config, pubspec, Uri.directory('$copy/.dart_tool/'));

    final tester = Directory('$copy/lib/_tester')..createSync();
    for (final p in used) {
      File('$here/flutter/shims/$p.dart').copySync('${tester.path}/$p.dart');
    }
    File('${tester.path}/main.dart').writeAsStringSync(entryPoint(package, used));
    Directory('$copy/web').createSync();
    File('$here/flutter/phone.html').copySync('$copy/web/index.html');

    await flutter([
      'build', 'web', '--release', '--no-minify-js', '--no-wasm-dry-run', '--no-web-resources-cdn', '-t', 'lib/_tester/main.dart', //
    ], copy);

    if (out.existsSync()) out.deleteSync(recursive: true);
    out.createSync(recursive: true);
    File('${out.path}/$marker').writeAsStringSync('');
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
    try {
      work.deleteSync(recursive: true);
    } on FileSystemException {
      stdout.writeln('Could not remove ${work.path}. You can delete it.');
    }
  }
}

Never fail(String message) => throw Problem(message);

/// Points every `dart:io` import in the app at the simulated one.
int useVirtualIo(Directory lib) {
  final pattern = RegExp(r'''^(\s*(?:import|export)\s+)(["'])dart:io\2''', multiLine: true);
  final web = RegExp(r'''if\s*\(\s*dart\.library\.(?:html|js|js_util|js_interop|ui_web)\b[^)]*\)\s*(["'])[^"']*\1''');
  final conditional = RegExp(r'''(if\s*\(\s*dart\.library\.)io\b''');
  var count = 0;
  for (final f in lib.listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
    final source = f.readAsStringSync();
    final adapted = source
        .replaceAllMapped(pattern, (m) => "${m[1]}'package:virtual_lan/io.dart'")
        // An app with separate web and phone code should use its phone code here.
        .replaceAll(web, '')
        .replaceAllMapped(conditional, (m) => '${m[1]}js_interop');
    if (adapted != source) {
      f.writeAsStringSync(adapted);
      count++;
    }
  }
  return count;
}

/// Packages keep their own dart:io, so say which ones will not see the simulated Wi-Fi.
void warnAbout(Map config, String pubspec, Uri base) {
  final direct = RegExp(r'^  (\w+):', multiLine: true).allMatches(pubspec.split(RegExp(r'^dev_dependencies:', multiLine: true)).first).map((m) => m[1]).toSet();
  final affected = <String>[];
  for (final p in (config['packages'] as List).cast<Map>()) {
    final name = p['name'] as String;
    if (!direct.contains(name) || plugins.contains(name) || {'flutter', 'virtual_lan', 'shared_preferences'}.contains(name)) continue;
    var root = p['rootUri'] as String;
    if (!root.endsWith('/')) root += '/';
    final lib = Directory.fromUri(base.resolve(root).resolve(p['packageUri'] as String? ?? 'lib/'));
    if (!lib.existsSync()) continue;
    final usesIo = lib.listSync(recursive: true).whereType<File>().any((f) =>
        f.path.endsWith('.dart') && f.readAsStringSync().contains(RegExp(r'''^\s*(import|export)\s+["']dart:io["']''', multiLine: true)));
    if (usesIo) affected.add(name);
  }
  if (affected.isNotEmpty) {
    stdout.writeln('Not simulated: ${affected.join(', ')}. In the tester these use the browser\'s own network '
        'and files, or fail. They cannot reach the other virtual phones.');
  }
}

String adaptPubspec(String source, String appPath) {
  final app = Uri.directory(appPath);
  final moved = source.replaceAllMapped(
      RegExp(r'''^(\s+path:\s*)["']?(\.[^"'\n#]*?)["']?\s*$''', multiLine: true),
      (m) => '${m[1]}${jsonEncode(app.resolve(m[2]!.replaceAll('\\', '/')).toFilePath())}');
  var s = moved.replaceFirst(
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

import 'package:flutter/semantics.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_web_plugins/url_strategy.dart';
import 'package:virtual_lan/src/lan.dart';
import 'package:$package/main.dart' as app;
${[for (final p in used) "import '$p.dart' as $p;"].join('\n')}

void main() => runZonedGuarded(() async {
  setUrlStrategy(null);
  await vlan.ready.toDart;
${[for (final p in used) '  $p.register();'].join('\n')}
  // The Android back button.
  // ignore: invalid_use_of_protected_member
  vlan.onBack = (() => unawaited(WidgetsBinding.instance.handlePopRoute())).toJS;
  app.main();
  // Lets a test script find text and buttons, which Flutter otherwise only draws.
  if (vlan.showSemantics ?? false) SemanticsBinding.instance.ensureSemantics();
}, (error, stack) => vlan.appError('Unhandled exception: \$error', '\$stack'));
''';

void prune(Directory web) {
  for (final e in web.listSync(recursive: true).whereType<File>()) {
    final p = e.path.replaceAll('\\', '/');
    if (p.contains('/canvaskit/') && (p.contains('skwasm') || p.contains('wimp') || p.endsWith('.symbols')) || RegExp(r'/(flutter_service_worker\.js|flutter\.js\.map|\.last_build_id)$').hasMatch(p)) {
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
  const missing = 'Flutter was not found. Install it, or add its bin folder to PATH, and try again.';
  final ProcessResult r;
  try {
    r = Process.runSync(_flutter, ['--version', '--machine'], runInShell: Platform.isWindows);
  } on ProcessException {
    fail(missing);
  }
  final text = r.stdout as String;
  if (r.exitCode != 0 || !text.contains('{')) fail('$missing\n${r.stderr}');
  return (jsonDecode(text.substring(text.indexOf('{'), text.lastIndexOf('}') + 1)) as Map)['flutterRoot'] as String;
}

Future<void> flutter(List<String> args, String dir) async {
  final p = await Process.start(_flutter, args,
      workingDirectory: dir, mode: ProcessStartMode.inheritStdio, runInShell: Platform.isWindows);
  if (await p.exitCode != 0) fail('flutter ${args.first} failed; see above.');
}
