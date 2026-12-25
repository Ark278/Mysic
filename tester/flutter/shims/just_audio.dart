// Lets package:just_audio play files from the phone's storage.
import 'dart:js_interop';

import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:just_audio_web/just_audio_web.dart';
import 'package:virtual_lan/src/files.dart';
import 'package:web/web.dart' as web;

void register() => JustAudioPlatform.instance = _Plugin();

class _Plugin extends JustAudioPlugin {
  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async => players[request.id] = _Player(id: request.id);
}

class _Player extends Html5AudioPlayer {
  _Player({required super.id});

  // One object URL per path, kept while the file is unchanged.
  static final Map<String, (DateTime, Uri)> _urls = {};

  @override
  Future<Duration?> loadUri(Uri uri, Duration? initialPosition) {
    if (!uri.isScheme('file')) return super.loadUri(uri, initialPosition);
    final file = File.fromUri(uri);
    final stamp = file.lastModifiedSync();
    final known = _urls[file.path];
    if (known != null && known.$1 == stamp) return super.loadUri(known.$2, initialPosition);
    if (known != null) web.URL.revokeObjectURL('${known.$2}');
    final type = file.path.toLowerCase().endsWith('.mp3') ? 'audio/mpeg' : '';
    final blob = web.Blob([file.readAsBytesSync().toJS].toJS, web.BlobPropertyBag(type: type));
    final url = Uri.parse(web.URL.createObjectURL(blob));
    _urls[file.path] = (stamp, url);
    return super.loadUri(url, initialPosition);
  }
}
