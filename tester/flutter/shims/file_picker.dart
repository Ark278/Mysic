// Files and folders for package:file_picker. Picked files land in the phone's
// storage, so the app gets a path just as it does on Android.
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:virtual_lan/src/files.dart';
import 'package:virtual_lan/src/lan.dart';

void register() => FilePicker.platform = _Picker();

const _groups = {
  FileType.image: ['jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp'],
  FileType.video: ['mp4', 'mkv', 'webm', 'mov', 'avi'],
  FileType.audio: ['mp3', 'wav', 'm4a', 'aac', 'ogg', 'flac'],
};

class _Picker extends FilePicker {
  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = true,
    int compressionQuality = 30,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    final extensions = type == FileType.custom
        ? allowedExtensions ?? const <String>[]
        : type == FileType.media
            ? [..._groups[FileType.image]!, ..._groups[FileType.video]!]
            : _groups[type] ?? const <String>[];
    onFileLoading?.call(FilePickerStatus.picking);
    final picked = await vlan.pickFiles([for (final e in extensions) e.toJS].toJS, allowMultiple).toDart;
    onFileLoading?.call(FilePickerStatus.done);
    if (picked == null || picked.length == 0) return null;
    return _Result([
      for (final f in picked.toDart)
        _file(f.name, f.bytes.toDart, withData: withData, withReadStream: withReadStream),
    ]);
  }

  static _File _file(String name, Uint8List bytes, {required bool withData, required bool withReadStream}) {
    final path = storeFile('/data/user/0/app/cache/file_picker/${DateTime.now().millisecondsSinceEpoch}/$name', bytes);
    return _File(
      path,
      name: name,
      size: bytes.length,
      bytes: withData ? bytes : null,
      readStream: withReadStream ? File(path).openRead() : null,
    );
  }

  @override
  Future<String?> getDirectoryPath({
    String? dialogTitle,
    bool lockParentWindow = false,
    String? initialDirectory,
  }) async =>
      (await vlan.pickFolder().toDart)?.toDart;

  @override
  Future<bool?> clearTemporaryFiles() async => true;
}

// The originals refuse to give a path in a browser.
class _File extends PlatformFile {
  _File(this._where, {required super.name, required super.size, super.bytes, super.readStream});
  final String _where;
  @override
  String? get path => _where;
}

class _Result extends FilePickerResult {
  const _Result(super.files);
  @override
  List<String?> get paths => [for (final f in files) f.path];
}
