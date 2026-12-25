/// Phone storage held in memory. Each virtual phone has its own. The page keeps
/// a copy, so files survive a restart of the app but not a reload of the page.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:js_interop';
import 'dart:typed_data';

import 'lan.dart';
import 'sink.dart';

class _Node {
  _Node(this.bytes) : modified = DateTime.now();
  Uint8List bytes;
  DateTime modified;
}

final Map<String, _Node> _files = {
  for (final e in savedByPhone('file:').entries) e.key: _Node(e.value as Uint8List),
};

void _setFile(String path, _Node node) {
  _files[path] = node;
  _keep(path, node);
}

void _keep(String path, _Node node) => vlan.save('file:$path', node.bytes.toJS);

_Node? _dropFile(String path) {
  vlan.save('file:$path', null);
  return _files.remove(path);
}

/// The folders an Android app may write to.
const _writable = ['/data/user/0/app', '/storage/emulated/0'];

void _checkWritable(String abs, String op, String path) {
  if (!_writable.any((w) => abs == w || _inside(abs, w))) {
    throw io.FileSystemException(op, path, const io.OSError('Read-only file system', 30));
  }
}

final Set<String> _dirs = {
  ...savedByPhone('dir:').keys,
  '/',
  '/data',
  '/data/user',
  '/data/user/0',
  '/data/user/0/app',
  '/data/user/0/app/cache',
  '/data/user/0/app/files',
  '/data/user/0/app/app_flutter',
  '/storage',
  '/storage/emulated',
  '/storage/emulated/0',
  '/storage/emulated/0/Android',
  '/storage/emulated/0/Android/data',
  '/storage/emulated/0/Android/data/app',
  '/storage/emulated/0/Android/data/app/cache',
  '/storage/emulated/0/Android/data/app/files',
  '/storage/emulated/0/Android/data/app/files/downloads',
  '/storage/emulated/0/Download',
  '/storage/emulated/0/Music',
  '/storage/emulated/0/Documents',
};
var _temp = 0;

String _abs(String path) {
  final parts = <String>[];
  for (final p in path.split('/')) {
    if (p == '..') {
      if (parts.isNotEmpty) parts.removeLast();
    } else if (p.isNotEmpty && p != '.') {
      parts.add(p);
    }
  }
  return '/${parts.join('/')}';
}

String _parent(String path) {
  final i = path.lastIndexOf('/');
  if (i < 0) return '.';
  return i == 0 ? '/' : path.substring(0, i);
}

const _noEntry = io.OSError('No such file or directory', 2);

Never _missing(String op, String path) => throw io.PathNotFoundException(path, _noEntry, op);

void _makeDir(String abs) {
  if (_dirs.contains(abs)) return;
  _checkWritable(abs, 'Creation failed', abs);
  for (var p = abs; _dirs.add(p); p = _parent(p)) {
    vlan.save('dir:$p', true.toJS);
  }
}

bool _inside(String path, String dir) => path != dir && path.startsWith(dir == '/' ? '/' : '$dir/');

/// Puts a file on the phone, as the system file picker does.
String storeFile(String path, Uint8List bytes) {
  final abs = _abs(path);
  _makeDir(_parent(abs));
  _setFile(abs, _Node(bytes));
  return abs;
}

abstract class FileSystemEntity implements io.FileSystemEntity {
  FileSystemEntity._(this.path);

  @override
  final String path;

  @override
  Uri get uri => Uri.file(path, windows: false);

  @override
  bool get isAbsolute => path.startsWith('/');

  @override
  Directory get parent => Directory(_parent(path));

  @override
  Future<bool> exists() async => existsSync();

  @override
  Future<String> resolveSymbolicLinks() async => _abs(path);

  @override
  String resolveSymbolicLinksSync() => _abs(path);

  @override
  Stream<io.FileSystemEvent> watch({int events = io.FileSystemEvent.all, bool recursive = false}) =>
      notSimulated('Watching files');

  @override
  Future<io.FileStat> stat() => notSimulated('FileStat');

  @override
  io.FileStat statSync() => notSimulated('FileStat');

  static String parentOf(String path) => _parent(path);

  static bool isFileSync(String path) => _files.containsKey(_abs(path));
  static bool isDirectorySync(String path) => _dirs.contains(_abs(path));
  static bool isLinkSync(String path) => false;
  static Future<bool> isFile(String path) async => isFileSync(path);
  static Future<bool> isDirectory(String path) async => isDirectorySync(path);
  static Future<bool> isLink(String path) async => false;

  static io.FileSystemEntityType typeSync(String path, {bool followLinks = true}) => isFileSync(path)
      ? io.FileSystemEntityType.file
      : isDirectorySync(path)
          ? io.FileSystemEntityType.directory
          : io.FileSystemEntityType.notFound;

  static Future<io.FileSystemEntityType> type(String path, {bool followLinks = true}) async => typeSync(path);
}

class File extends FileSystemEntity implements io.File {
  File(super.path) : super._();
  factory File.fromUri(Uri uri) => File(uri.toFilePath(windows: false));

  String get _key => _abs(path);
  _Node _need(String op) => _files[_key] ?? _missing(op, path);

  @override
  File get absolute => File(isAbsolute ? path : _key);

  @override
  bool existsSync() => _files.containsKey(_key);

  @override
  void createSync({bool recursive = false, bool exclusive = false}) {
    if (existsSync()) {
      if (exclusive) throw io.PathExistsException(path, const io.OSError('File exists', 17), 'Cannot create file');
      return;
    }
    if (recursive) _makeDir(_parent(_key));
    _put(Uint8List(0), io.FileMode.write);
  }

  void _put(Uint8List bytes, io.FileMode mode) {
    if (!_dirs.contains(_parent(_key))) _missing('Cannot open file', path);
    _checkWritable(_key, 'Cannot open file', path);
    final old = _files[_key];
    if (old != null && (mode == io.FileMode.append || mode == io.FileMode.writeOnlyAppend)) {
      old.bytes = Uint8List(old.bytes.length + bytes.length)
        ..setAll(0, old.bytes)
        ..setAll(old.bytes.length, bytes);
      old.modified = DateTime.now();
      _keep(_key, old);
    } else {
      _setFile(_key, _Node(bytes));
    }
  }

  @override
  void deleteSync({bool recursive = false}) {
    if (_dropFile(_key) == null) _missing('Cannot delete file', path);
  }

  @override
  File renameSync(String newPath) {
    final node = _need('Cannot rename file to $newPath');
    final to = _abs(newPath);
    if (!_dirs.contains(_parent(to))) _missing('Cannot rename file to $newPath', path);
    _checkWritable(to, 'Cannot rename file to $newPath', path);
    _dropFile(_key);
    _setFile(to, node);
    return File(newPath);
  }

  @override
  File copySync(String newPath) {
    final node = _need('Cannot copy file to $newPath');
    return File(newPath).._put(Uint8List.fromList(node.bytes), io.FileMode.write);
  }

  @override
  int lengthSync() => _need('Cannot retrieve length of file').bytes.length;

  @override
  DateTime lastModifiedSync() => _need('Cannot retrieve modification time').modified;

  @override
  void setLastModifiedSync(DateTime time) => _need('Failed to set file modification time').modified = time;

  @override
  DateTime lastAccessedSync() => lastModifiedSync();

  @override
  void setLastAccessedSync(DateTime time) => _need('Failed to set file access time');

  @override
  Uint8List readAsBytesSync() => Uint8List.fromList(_need('Cannot open file').bytes);

  @override
  String readAsStringSync({Encoding encoding = utf8}) => encoding.decode(readAsBytesSync());

  @override
  List<String> readAsLinesSync({Encoding encoding = utf8}) =>
      const LineSplitter().convert(readAsStringSync(encoding: encoding));

  @override
  void writeAsBytesSync(List<int> bytes, {io.FileMode mode = io.FileMode.write, bool flush = false}) =>
      _put(Uint8List.fromList(bytes), mode);

  @override
  void writeAsStringSync(String contents,
          {io.FileMode mode = io.FileMode.write, Encoding encoding = utf8, bool flush = false}) =>
      writeAsBytesSync(encoding.encode(contents), mode: mode);

  @override
  Stream<List<int>> openRead([int? start, int? end]) async* {
    final bytes = _need('Cannot open file').bytes;
    final stop = end == null || end > bytes.length ? bytes.length : end;
    for (var i = start ?? 0; i < stop; i += 65536) {
      yield Uint8List.fromList(Uint8List.sublistView(bytes, i, i + 65536 > stop ? stop : i + 65536));
    }
  }

  @override
  io.IOSink openWrite({io.FileMode mode = io.FileMode.write, Encoding encoding = utf8}) =>
      _FileSink(this, mode)..encoding = encoding;

  @override
  Future<File> create({bool recursive = false, bool exclusive = false}) async {
    createSync(recursive: recursive, exclusive: exclusive);
    return this;
  }

  @override
  Future<File> delete({bool recursive = false}) async {
    deleteSync();
    return this;
  }

  @override
  Future<File> rename(String newPath) async => renameSync(newPath);
  @override
  Future<File> copy(String newPath) async => copySync(newPath);
  @override
  Future<int> length() async => lengthSync();
  @override
  Future<DateTime> lastModified() async => lastModifiedSync();
  @override
  Future setLastModified(DateTime time) async => setLastModifiedSync(time);
  @override
  Future<DateTime> lastAccessed() async => lastAccessedSync();
  @override
  Future setLastAccessed(DateTime time) async => setLastAccessedSync(time);
  @override
  Future<Uint8List> readAsBytes() async => readAsBytesSync();
  @override
  Future<String> readAsString({Encoding encoding = utf8}) async => readAsStringSync(encoding: encoding);
  @override
  Future<List<String>> readAsLines({Encoding encoding = utf8}) async => readAsLinesSync(encoding: encoding);

  @override
  Future<File> writeAsBytes(List<int> bytes, {io.FileMode mode = io.FileMode.write, bool flush = false}) async {
    writeAsBytesSync(bytes, mode: mode);
    return this;
  }

  @override
  Future<File> writeAsString(String contents,
      {io.FileMode mode = io.FileMode.write, Encoding encoding = utf8, bool flush = false}) async {
    writeAsStringSync(contents, mode: mode, encoding: encoding);
    return this;
  }

  @override
  Future<io.RandomAccessFile> open({io.FileMode mode = io.FileMode.read}) => notSimulated('RandomAccessFile');

  @override
  io.RandomAccessFile openSync({io.FileMode mode = io.FileMode.read}) => notSimulated('RandomAccessFile');

  @override
  String toString() => "File: '$path'";
}

class _FileSink with SinkBase {
  _FileSink(this._file, io.FileMode mode) {
    try {
      final append = mode == io.FileMode.append || mode == io.FileMode.writeOnlyAppend;
      _file._put(Uint8List(0), mode);
      if (append) _buffer.add(_file.readAsBytesSync());
    } catch (e, s) {
      sinkFail(e, s);
    }
  }

  final File _file;
  final BytesBuilder _buffer = BytesBuilder();

  @override
  Future<void> sinkWrite(Uint8List data) async => _buffer.add(data);

  @override
  Future<void> flush() async {
    await super.flush();
    _save();
  }

  void _save() {
    // A file deleted or renamed while open stays that way.
    final node = _files[_file._key];
    if (node != null) {
      node.bytes = _buffer.toBytes();
      node.modified = DateTime.now();
      _keep(_file._key, node);
    }
  }

  @override
  Future<void> sinkClose() async => _save();
}

class Directory extends FileSystemEntity implements io.Directory {
  Directory(super.path) : super._();
  factory Directory.fromUri(Uri uri) => Directory(uri.toFilePath(windows: false));

  static Directory get current => Directory('/');
  static Directory get systemTemp => Directory('/data/user/0/app/cache');

  String get _key => _abs(path);

  @override
  Directory get absolute => Directory(isAbsolute ? path : _key);

  @override
  bool existsSync() => _dirs.contains(_key);

  @override
  void createSync({bool recursive = false}) {
    if (!recursive && !_dirs.contains(_parent(_key))) _missing('Creation failed', path);
    _makeDir(_key);
  }

  @override
  Directory createTempSync([String? prefix]) => Directory('$path/${prefix ?? ''}${_temp++}')..createSync();

  @override
  void deleteSync({bool recursive = false}) {
    if (!existsSync()) _missing('Deletion failed', path);
    final busy = _files.keys.followedBy(_dirs).any((p) => _inside(p, _key));
    if (busy && !recursive) {
      throw io.FileSystemException('Deletion failed', path, const io.OSError('Directory not empty', 39));
    }
    _files.keys.where((p) => _inside(p, _key)).toList().forEach(_dropFile);
    for (final p in _dirs.where((p) => p == _key || _inside(p, _key)).toList()) {
      _dirs.remove(p);
      vlan.save('dir:$p', null);
    }
  }

  @override
  Directory renameSync(String newPath) {
    if (!existsSync()) _missing('Rename failed', path);
    final from = _key, to = _abs(newPath);
    _checkWritable(to, 'Rename failed', path);
    String move(String p) => to + p.substring(from.length);
    for (final p in _files.keys.where((p) => _inside(p, from)).toList()) {
      _setFile(move(p), _dropFile(p)!);
    }
    for (final p in _dirs.where((p) => p == from || _inside(p, from)).toList()) {
      _dirs.remove(p);
      vlan.save('dir:$p', null);
      _makeDir(move(p));
    }
    return Directory(newPath);
  }

  @override
  List<FileSystemEntity> listSync({bool recursive = false, bool followLinks = true}) {
    if (!existsSync()) _missing('Directory listing failed', path);
    final base = path.endsWith('/') ? path.substring(0, path.length - 1) : path;
    final prefix = _key == '/' ? '' : _key;
    bool wanted(String p) => _inside(p, _key) && (recursive || _parent(p) == _key);
    return [
      for (final p in _dirs)
        if (wanted(p)) Directory(base + p.substring(prefix.length)),
      for (final p in _files.keys)
        if (wanted(p)) File(base + p.substring(prefix.length)),
    ];
  }

  @override
  Stream<FileSystemEntity> list({bool recursive = false, bool followLinks = true}) async* {
    yield* Stream.fromIterable(listSync(recursive: recursive));
  }

  @override
  Future<Directory> create({bool recursive = false}) async {
    createSync(recursive: recursive);
    return this;
  }

  @override
  Future<Directory> createTemp([String? prefix]) async => createTempSync(prefix);

  @override
  Future<Directory> delete({bool recursive = false}) async {
    deleteSync(recursive: recursive);
    return this;
  }

  @override
  Future<Directory> rename(String newPath) async => renameSync(newPath);

  @override
  String toString() => "Directory: '$path'";
}
