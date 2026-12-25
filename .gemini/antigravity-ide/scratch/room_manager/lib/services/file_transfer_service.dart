// ignore_for_file: avoid_print

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../models/file_metadata.dart';
import 'download_manager.dart';

/// Streams [file] through sha256 without loading it into memory.
Future<String> sha256OfFile(File file) async =>
    (await sha256.bind(file.openRead()).first).toString();

/// One file this device is offering to the room.
class _Share {
  _Share(this.file, this.metadata);
  final File file;
  final FileMetadata metadata;
  String get token => metadata.authToken!;

  /// Responses currently streaming this file.
  final Set<HttpResponse> inFlight = {};
}

/// One download this device is running.
class _Download {
  _Download(this.metadata);
  final FileMetadata metadata;
  HttpClient? client;
  bool cancelled = false;
}

class _DigestSink implements Sink<Digest> {
  Digest? value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}

class _CancelledException implements Exception {
  @override
  String toString() => 'Download cancelled';
}

/// Shares files with the room over HTTP and downloads files others share.
///
/// Every share is a separate transfer identified by its transfer id
/// ([FileMetadata.transferId], the same value as `fileId`). One long-lived
/// HTTP server per device (started on the first share) serves every active
/// share at `/<transferId>?token=<token>`; an unknown or revoked id gets 404
/// and a wrong token 403. Receivers track each transfer separately, so
/// several files can download at once.
class FileTransferService extends ChangeNotifier {
  HttpServer? _fileServer;
  Future<HttpServer>? _starting;

  /// Active shares by transfer id, in the order they were shared.
  final Map<String, _Share> _shares = {};

  /// Every transfer id this device has shared (active or revoked), so
  /// transfer statuses for them are still recorded.
  final Set<String> _myTransferIds = {};

  /// Downloads in progress, by transfer id.
  final Map<String, _Download> _downloads = {};

  /// Metadata of every transfer announced to this device, by transfer id.
  final Map<String, FileMetadata> _received = {};

  /// Final save paths taken by downloads in progress.
  final Set<String> _reservedPaths = {};

  FileMetadata? _pendingMetadata;
  FileMetadata? _lastAvailableMetadata;
  final DownloadManager _downloadManager = DownloadManager();

  void Function(Map<String, dynamic> message)? onSendMessage;

  /// This device's user id, sent as `receiverUserId` in transfer statuses.
  String? localUserId;
  String? _customStoragePath;
  bool _disposed = false;

  /// sha256 -> local path of a file with that content (the original file for
  /// a sender, the downloaded file for a receiver).
  final Map<String, String> _pathByHash = {};
  final StreamController<String> _fileAvailable =
      StreamController<String>.broadcast();

  /// Emits a sha256 each time a file with that hash becomes available locally
  /// (shared, downloaded, or found already on disk).
  Stream<String> get fileAvailable => _fileAvailable.stream;

  DownloadManager get downloadManager => _downloadManager;

  /// The most recent active share, or null when nothing is shared.
  FileMetadata? get sharedFileMetadata =>
      _shares.isEmpty ? null : _shares.values.last.metadata;

  /// Every active share, oldest first.
  List<FileMetadata> get activeShares =>
      _shares.values.map((s) => s.metadata).toList(growable: false);

  /// True while [transferId] is being shared from this device.
  bool isSharingTransfer(String transferId) => _shares.containsKey(transferId);

  /// Transfer ids being downloaded right now.
  Set<String> get activeDownloadIds => Set.unmodifiable(_downloads.keys);

  /// Metadata announced for [transferId] (by another device), if any.
  FileMetadata? receivedMetadata(String transferId) => _received[transferId];

  FileMetadata? get pendingMetadata => _pendingMetadata;

  /// The most recent file that is on this device: shared from here, finished
  /// downloading, or announced by another member and already present.
  FileMetadata? get lastAvailableMetadata => _lastAvailableMetadata;
  int? get transferPort => _fileServer?.port;
  bool get isSharing => _shares.isNotEmpty;
  bool get hasPendingMetadata => _pendingMetadata != null;

  /// The sender of the most recent active share (this device's user).
  String? get senderUserId => sharedFileMetadata?.senderUserId;
  String? get customStoragePath => _customStoragePath;

  set customStoragePath(String? path) {
    _customStoragePath = path;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<Directory> getStorageDirectory() async {
    if (_customStoragePath != null) {
      try {
        final dir = Directory(_customStoragePath!);
        if (!await dir.exists()) {
          await dir.create(recursive: true);
        }
        return dir;
      } catch (e) {
        print('[STORAGE] Custom path failed ($e) — falling back to default');
      }
    }

    Directory? dir;
    try {
      final downloads = await getDownloadsDirectory();
      if (downloads != null) {
        dir = Directory('${downloads.path}/InSync');
      }
    } catch (_) {}
    dir ??= Directory('${Directory.systemTemp.path}/shared_files');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  void _indexFile(String hash, String path) {
    final isNew = _pathByHash[hash] != path;
    // A path holds one content: drop entries for whatever was there before.
    _pathByHash.removeWhere((h, p) => p == path && h != hash);
    _pathByHash[hash] = path;
    if (isNew && !_fileAvailable.isClosed) _fileAvailable.add(hash);
  }

  /// Local path of a file whose content hash is [sha256Hash], or null.
  /// Uses the in-memory index first, then scans the storage directory
  /// (hashing only files not indexed yet).
  Future<String?> localPathFor(String sha256Hash) async {
    final known = _pathByHash[sha256Hash];
    if (known != null) {
      if (await File(known).exists()) return known;
      _pathByHash.remove(sha256Hash);
    }
    final dir = await getStorageDirectory();
    if (!await dir.exists()) return null;
    final indexedPaths = _pathByHash.values.toSet();
    await for (final entity in dir.list()) {
      if (entity is! File ||
          indexedPaths.contains(entity.path) ||
          entity.path.endsWith('.part')) {
        continue;
      }
      try {
        final hash = await sha256OfFile(entity);
        _indexFile(hash, entity.path);
        if (hash == sha256Hash) return entity.path;
      } catch (_) {}
    }
    return null;
  }

  /// Completes with the local path once a file with [sha256Hash] is available
  /// (e.g. after its download finishes), or null after [timeout].
  Future<String?> waitForFile(String sha256Hash,
      {Duration timeout = const Duration(minutes: 5)}) async {
    final completer = Completer<String?>();
    final sub = fileAvailable.listen((hash) {
      final path = _pathByHash[hash];
      if (hash == sha256Hash && path != null && !completer.isCompleted) {
        completer.complete(path);
      }
    });
    try {
      final now = await localPathFor(sha256Hash);
      if (now != null && !completer.isCompleted) completer.complete(now);
      return await completer.future
          .timeout(timeout, onTimeout: () => null);
    } finally {
      await sub.cancel();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    for (final d in _downloads.values) {
      d.cancelled = true;
      d.client?.close(force: true);
    }
    _fileServer?.close(force: true);
    _fileServer = null;
    _fileAvailable.close();
    super.dispose();
  }

  String _randomHex(int length) {
    final random = Random.secure();
    return List.generate(length, (_) => random.nextInt(16).toRadixString(16))
        .join();
  }

  // ───────────────────────────── sender ─────────────────────────────

  Future<HttpServer> _ensureServer() {
    final running = _fileServer;
    if (running != null) return Future.value(running);
    return _starting ??= () async {
      try {
        final server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
        server.listen(_handleRequest);
        _fileServer = server;
        print('[FILE SERVER] Started on port ${server.port}');
        return server;
      } finally {
        _starting = null;
      }
    }();
  }

  /// Shares [file] with the room as a new transfer. Earlier shares stay
  /// available (and their downloads keep running) until [stopShare] or
  /// [stopSharing].
  Future<FileMetadata> shareFile({
    required File file,
    required String senderUserId,
    required String senderName,
    String? senderIp,
  }) async {
    final hash = await sha256OfFile(file);
    final fileSize = await file.length();
    final fileName = file.uri.pathSegments.last;
    final server = await _ensureServer();

    final metadata = FileMetadata(
      fileId: _randomHex(16),
      fileName: fileName,
      fileSize: fileSize,
      sha256Hash: hash,
      transferPort: server.port,
      senderUserId: senderUserId,
      senderName: senderName,
      senderIp: senderIp,
      authToken: _randomHex(32),
    );
    _shares[metadata.transferId] = _Share(file, metadata);
    _myTransferIds.add(metadata.transferId);

    print('[FILE SHARE] transferId=${metadata.transferId} file=$fileName '
        'size=$fileSize sha256=$hash port=${server.port} senderIp=$senderIp');

    _indexFile(hash, file.absolute.path);
    _lastAvailableMetadata = metadata;

    onSendMessage?.call({
      'type': 'FILE_METADATA',
      'payload': metadata.toJson(),
    });

    _notify();
    return metadata;
  }

  /// Offers this device's copy of [original]'s file as a new transfer, without
  /// announcing it. Returns null when the file is not on this device.
  Future<FileMetadata?> reshare(
    FileMetadata original, {
    required String senderUserId,
    required String senderName,
    String? senderIp,
  }) async {
    final path = await localPathFor(original.sha256Hash);
    if (path == null) return null;
    final server = await _ensureServer();
    final metadata = FileMetadata(
      fileId: _randomHex(16),
      fileName: original.fileName,
      fileSize: original.fileSize,
      sha256Hash: original.sha256Hash,
      transferPort: server.port,
      senderUserId: senderUserId,
      senderName: senderName,
      senderIp: senderIp,
      authToken: _randomHex(32),
    );
    _shares[metadata.transferId] = _Share(File(path), metadata);
    _myTransferIds.add(metadata.transferId);
    _notify();
    return metadata;
  }

  void _handleRequest(HttpRequest request) {
    final response = request.response;
    final segments = request.uri.pathSegments.where((s) => s.isNotEmpty);
    final token = request.uri.queryParameters['token'];
    _Share? share;
    if (segments.length == 1) {
      share = _shares[segments.first];
    } else if (segments.isEmpty && token != null) {
      // Legacy receivers request `/?token=...`.
      for (final s in _shares.values) {
        if (s.token == token) share = s;
      }
    }

    if (share == null) {
      print('[FILE SERVER] 404 ${request.uri.path}');
      response.statusCode = HttpStatus.notFound;
      response.write('Not found: unknown or revoked transfer');
      response.close().catchError((_) {});
      return;
    }
    if (token != share.token) {
      print('[FILE SERVER] 403 ${request.uri.path}');
      response.statusCode = HttpStatus.forbidden;
      response.write('Forbidden: Invalid download token');
      response.close().catchError((_) {});
      return;
    }
    _serveShare(share, response);
  }

  Future<void> _serveShare(_Share share, HttpResponse response) async {
    share.inFlight.add(response);
    try {
      final length = await share.file.length();
      response.headers
        ..set(HttpHeaders.contentTypeHeader, 'application/octet-stream')
        ..set('Content-Disposition',
            'attachment; filename="${share.metadata.fileName}"')
        ..contentLength = length;
      response.statusCode = HttpStatus.ok;
      await response.addStream(share.file.openRead());
      await response.close();
    } catch (e) {
      print('[FILE SERVER] transfer ${share.metadata.transferId} ended: $e');
    } finally {
      share.inFlight.remove(response);
    }
  }

  /// Revokes the share [transferId]: new requests get 404 and downloads in
  /// progress are cut off (receivers report a failure).
  Future<void> stopShare(String transferId) async {
    final share = _shares.remove(transferId);
    if (share == null) return;
    print('[FILE SHARE] revoked $transferId');
    for (final response in share.inFlight.toList()) {
      // Destroys the connection on the next tick.
      response.deadline = Duration.zero;
    }
    _notify();
  }

  /// Stops every share and the file server.
  Future<void> stopSharing() async {
    _shares.clear();
    HttpServer? server = _fileServer;
    if (server == null && _starting != null) {
      try {
        server = await _starting;
      } catch (_) {}
    }
    _fileServer = null;
    await server?.close(force: true);
    _notify();
  }

  // ──────────────────────────── receiver ────────────────────────────

  void receiveMetadata(FileMetadata metadata) {
    print('[METADATA RECEIVED] ${metadata.toJson()}');
    _received[metadata.transferId] = metadata;
    _pendingMetadata = metadata;
    _notify();
  }

  /// Whether a file with this content is known to be on this device.
  bool hasFile(String sha256Hash) => _pathByHash.containsKey(sha256Hash);

  /// Downloads [metadata]'s file unless this device already has it. For files
  /// that were announced before this device joined the room.
  Future<void> fetch(FileMetadata metadata) async {
    if (await localPathFor(metadata.sha256Hash) != null || _disposed) return;
    // A download of the same content from someone who has since left would
    // only time out.
    for (final d in _downloads.values.toList()) {
      if (d.metadata.sha256Hash == metadata.sha256Hash &&
          d.metadata.transferId != metadata.transferId) {
        await cancelDownload(d.metadata.transferId);
      }
    }
    _received[metadata.transferId] = metadata;
    await startDownload(
        host: metadata.senderIp ?? '127.0.0.1', metadata: metadata);
  }

  void clearPendingMetadata() {
    _pendingMetadata = null;
    _notify();
  }

  /// A free path in storage for [metadata]'s file: `name.ext`, or
  /// `name (1).ext`, `name (2).ext`... when that name is taken by another
  /// file or by a download in progress.
  Future<String> _savePathFor(FileMetadata metadata) async {
    final dir = await getStorageDirectory();
    String cleanFileName = metadata.fileName
        .replaceAll('\\', '/')
        .split('/')
        .last
        .replaceAll(RegExp(r'\.\.+'), '');
    if (cleanFileName.isEmpty) {
      cleanFileName = 'unnamed_file_${metadata.fileId}';
    }
    final dot = cleanFileName.lastIndexOf('.');
    final stem = dot > 0 ? cleanFileName.substring(0, dot) : cleanFileName;
    final ext = dot > 0 ? cleanFileName.substring(dot) : '';
    var candidate = '${dir.path}/$cleanFileName';
    for (var i = 1;
        _reservedPaths.contains(candidate) ||
            await FileSystemEntity.type(candidate) !=
                FileSystemEntityType.notFound;
        i++) {
      candidate = '${dir.path}/$stem ($i)$ext';
    }
    return candidate;
  }

  Future<bool> fileExistsLocally(String sha256Hash) async =>
      await localPathFor(sha256Hash) != null;

  void handleRoomMessage(Map<String, dynamic> message) {
    final type = message['type'] as String?;
    final payload = message['payload'] as Map<String, dynamic>?;
    if (type == null || payload == null) return;

    if (type == 'FILE_METADATA') {
      try {
        final metadata = FileMetadata.fromJson(payload);
        if (_myTransferIds.contains(metadata.transferId)) return;
        receiveMetadata(metadata);
        _autoDownloadIfNeeded(metadata);
      } catch (e, s) {
        print('[HANDLE ROOM MESSAGE ERROR] $e\n$s');
      }
    } else if (type == 'FILE_TRANSFER_STATUS') {
      final transferId =
          (payload['transferId'] ?? payload['fileId']) as String?;
      if (transferId == null) return;
      if (!_myTransferIds.contains(transferId)) {
        // Not one of this device's shares.
        return;
      }
      final success = payload['success'] as bool? ?? false;
      final error = payload['error'] as String?;
      final receiverUserId = payload['receiverUserId'] as String? ??
          payload['senderUserId'] as String? ??
          'unknown';
      final alreadyHas = payload['alreadyHas'] as bool? ?? false;
      print('[TRANSFER STATUS] transferId=$transferId from=$receiverUserId '
          'success=$success alreadyHas=$alreadyHas error=$error');
      _downloadManager.recordTransferResult(TransferResult(
        receiverUserId: receiverUserId,
        receiverName: receiverUserId,
        fileId: transferId,
        success: success,
        alreadyHas: alreadyHas,
        error: error,
      ));
      _notify();
    }
  }

  Future<void> testConnection(String host, int port) async {
    print('[CONNECTION TEST] Attempting to connect to $host:$port');
    try {
      final socket = await Socket.connect(
        host,
        port,
        timeout: const Duration(seconds: 5),
      );
      print('[CONNECTION TEST] SUCCESS: Connected to $host:$port');
      socket.destroy();
    } catch (e) {
      print('[CONNECTION TEST] FAILED: ${e.runtimeType}: $e');
    }
  }

  /// The URL a receiver fetches [metadata]'s file from on [host].
  static Uri downloadUri(String host, FileMetadata metadata) => Uri(
        scheme: 'http',
        host: host,
        port: metadata.transferPort,
        pathSegments: [metadata.transferId],
        queryParameters: {
          if (metadata.authToken != null) 'token': metadata.authToken!,
        },
      );

  /// Downloads [metadata]'s file from [host]. Does nothing if that transfer
  /// is already downloading. Never throws: failures are recorded on the
  /// task and reported to the sender.
  Future<void> startDownload({
    required String host,
    required FileMetadata metadata,
    String? savePath,
  }) async {
    final id = metadata.transferId;
    if (_downloads.containsKey(id)) {
      print('[DOWNLOAD] $id already in progress');
      return;
    }
    final download = _Download(metadata);
    _downloads[id] = download;
    _received.putIfAbsent(id, () => metadata);

    final startTime = DateTime.now();
    _downloadManager.addTask(DownloadTask(
      fileId: id,
      fileName: metadata.fileName,
      totalBytes: metadata.fileSize,
      startTime: startTime,
    ));
    if (_pendingMetadata?.transferId == id) _pendingMetadata = null;

    String? finalPath;
    File? partFile;
    try {
      finalPath = savePath ?? await _savePathFor(metadata);
      _reservedPaths.add(finalPath);
      partFile = File('$finalPath.part');
      _downloadManager.markDownloading(id);
      _notify();

      final uri = downloadUri(host, metadata);
      print('[DOWNLOAD START] $id ${metadata.fileName} '
          '(${metadata.fileSize} bytes) from $uri -> $finalPath');

      if (download.cancelled) throw _CancelledException();
      final client = download.client = HttpClient();
      final request = await client.getUrl(uri);
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException('Server returned HTTP ${response.statusCode}',
            uri: uri);
      }

      await _saveResponseToFile(
        response: response,
        partFile: partFile,
        download: download,
      );
      if (download.cancelled) throw _CancelledException();
      await partFile.rename(finalPath);

      final task = _downloadManager.getTask(id);
      if (task != null) task.elapsed = DateTime.now().difference(startTime);
      _downloadManager.completeTask(id);
      _indexFile(metadata.sha256Hash, File(finalPath).absolute.path);
      _lastAvailableMetadata = metadata;
      _sendTransferStatus(metadata, true, null);
      print('[DOWNLOAD COMPLETED] $id -> $finalPath');
    } catch (e) {
      final cancelled = download.cancelled;
      print('[DOWNLOAD ${cancelled ? 'CANCELLED' : 'FAILED'}] $id: $e');
      try {
        if (partFile != null && await partFile.exists()) {
          await partFile.delete();
        }
      } catch (_) {}
      final error = cancelled ? 'Download cancelled' : e.toString();
      if (cancelled) {
        _downloadManager.cancelTask(id);
      } else {
        _downloadManager.failTask(id, error);
      }
      _sendTransferStatus(metadata, false, error);
    } finally {
      download.client?.close(force: true);
      if (finalPath != null) _reservedPaths.remove(finalPath);
      _downloads.remove(id);
      _notify();
    }
  }

  /// Aborts the download of [transferId]: closes the HTTP request, deletes
  /// the partial file, marks the task cancelled and tells the sender.
  /// Completes once the download has wound down.
  Future<void> cancelDownload(String transferId) async {
    final download = _downloads[transferId];
    if (download == null) return;
    download.cancelled = true;
    download.client?.close(force: true);
    final sw = Stopwatch()..start();
    while (_downloads[transferId] == download &&
        sw.elapsed < const Duration(seconds: 10)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  /// Downloads [transferId] again (after a failure or cancel). Does nothing
  /// if it is downloading now or this device never received its metadata.
  Future<void> retryDownload(String transferId) async {
    final metadata = _received[transferId];
    if (metadata == null || _downloads.containsKey(transferId)) return;
    await startDownload(
        host: metadata.senderIp ?? '127.0.0.1', metadata: metadata);
  }

  void _sendTransferStatus(FileMetadata metadata, bool success, String? error,
      {bool alreadyHas = false}) {
    onSendMessage?.call({
      'type': 'FILE_TRANSFER_STATUS',
      'payload': {
        'fileId': metadata.fileId,
        'transferId': metadata.transferId,
        'senderUserId': metadata.senderUserId,
        'receiverUserId': localUserId,
        'success': success,
        'alreadyHas': alreadyHas,
        // ignore: use_null_aware_elements
        if (error != null) 'error': error,
      },
    });
  }

  /// Writes [response] to [partFile], hashing as it goes, and checks the
  /// size and sha256 against the transfer's metadata.
  Future<void> _saveResponseToFile({
    required HttpClientResponse response,
    required File partFile,
    required _Download download,
  }) async {
    final metadata = download.metadata;
    final id = metadata.transferId;
    if (!await partFile.parent.exists()) {
      await partFile.parent.create(recursive: true);
    }
    final digest = _DigestSink();
    final hasher = sha256.startChunkedConversion(digest);
    final sink = partFile.openWrite();
    var received = 0;
    var lastNotified = 0;
    final total = metadata.fileSize;
    try {
      await for (final chunk in response) {
        if (download.cancelled) throw _CancelledException();
        sink.add(chunk);
        hasher.add(chunk);
        received += chunk.length;
        _downloadManager.updateProgress(id, received);
        // Notify UI listeners about every 2 %.
        if (total <= 0 || received - lastNotified >= total ~/ 50) {
          lastNotified = received;
          _notify();
        }
      }
    } finally {
      await sink.close();
    }
    hasher.close();
    if (download.cancelled) throw _CancelledException();
    if (received != total) {
      throw HttpException(
          'Transfer incomplete: got $received of $total bytes');
    }
    final hash = digest.value.toString();
    print('[HASH VERIFICATION] $id expected=${metadata.sha256Hash} '
        'actual=$hash');
    if (hash != metadata.sha256Hash) {
      throw Exception(
          'SHA256 mismatch: expected ${metadata.sha256Hash}, got $hash');
    }
  }

  Future<void> _autoDownloadIfNeeded(FileMetadata metadata) async {
    final id = metadata.transferId;
    final existing = _downloadManager.getTask(id);
    if (_downloads.containsKey(id) ||
        existing?.status == DownloadStatus.completed) {
      print('[AUTO DOWNLOAD SKIP] $id already downloading or done');
      return;
    }
    // Reserve the transfer before the first await so a duplicate
    // FILE_METADATA arriving meanwhile does not start a second download.
    final placeholder = _Download(metadata);
    _downloads[id] = placeholder;
    bool exists;
    try {
      exists = await fileExistsLocally(metadata.sha256Hash);
    } finally {
      if (_downloads[id] == placeholder) _downloads.remove(id);
    }
    if (placeholder.cancelled) return;
    if (exists) {
      print('[AUTO DOWNLOAD SKIP] $id: file already exists locally');
      _lastAvailableMetadata = metadata;
      _notify();
      _sendTransferStatus(metadata, true, null, alreadyHas: true);
      return;
    }
    await startDownload(
        host: metadata.senderIp ?? '127.0.0.1', metadata: metadata);
  }
}
