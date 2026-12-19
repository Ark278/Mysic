// ignore_for_file: avoid_print

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../models/file_metadata.dart';
import 'download_manager.dart';

class FileTransferService extends ChangeNotifier {
  HttpServer? _fileServer;
  int? _transferPort;
  FileMetadata? _sharedFileMetadata;

  FileMetadata? _pendingMetadata;
  FileMetadata? _lastAvailableMetadata;
  final DownloadManager _downloadManager = DownloadManager();

  void Function(Map<String, dynamic> message)? onSendMessage;

  String? _senderUserId;
  String? _localUserId;
  String? _customStoragePath;

  /// sha256 -> local path of a file with that content (the original file for
  /// a sender, the downloaded file for a receiver).
  final Map<String, String> _pathByHash = {};
  final StreamController<String> _fileAvailable =
      StreamController<String>.broadcast();

  /// Emits a sha256 each time a file with that hash becomes available locally
  /// (shared, downloaded, or found already on disk).
  Stream<String> get fileAvailable => _fileAvailable.stream;

  DownloadManager get downloadManager => _downloadManager;
  FileMetadata? get sharedFileMetadata => _sharedFileMetadata;
  FileMetadata? get pendingMetadata => _pendingMetadata;

  /// The most recent file that is on this device: shared from here, finished
  /// downloading, or announced by another member and already present.
  FileMetadata? get lastAvailableMetadata => _lastAvailableMetadata;
  int? get transferPort => _transferPort;
  bool get isSharing => _fileServer != null;
  bool get hasPendingMetadata => _pendingMetadata != null;
  String? get senderUserId => _senderUserId;
  String? get localUserId => _localUserId;
  String? get customStoragePath => _customStoragePath;

  set localUserId(String? id) => _localUserId = id;

  set customStoragePath(String? path) {
    _customStoragePath = path;
    notifyListeners();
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
  /// Uses the in-memory index first, then scans the storage directory.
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
      if (entity is! File || indexedPaths.contains(entity.path)) continue;
      try {
        final hash = sha256.convert(await entity.readAsBytes()).toString();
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
    _fileAvailable.close();
    super.dispose();
  }

  String _generateFileId() {
    final random = Random.secure();
    return List.generate(16, (_) => random.nextInt(16).toRadixString(16)).join();
  }

  Future<FileMetadata> shareFile({
    required File file,
    required String senderUserId,
    required String senderName,
    String? senderIp,
  }) async {
    await _closeFileServer();

    final fileId = _generateFileId();
    final bytes = await file.readAsBytes();
    final hash = sha256.convert(bytes).toString();
    final fileSize = bytes.length;
    final fileName = file.uri.pathSegments.last;

    final String authToken = _generateFileId(); // reuse secure file ID generator for token

    _fileServer = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    _transferPort = _fileServer!.port;

    print('═══════════════════════════════════════════════');
    print('[FILE SERVER] Started');
    print('[FILE SERVER] Sender userId: $senderUserId');
    print('[FILE SERVER] Sender name: $senderName');
    print('[FILE SERVER] Sender IP: $senderIp');
    print('[FILE SERVER] Bound address: ${_fileServer!.address.address}');
    print('[FILE SERVER] Port: ${_fileServer!.port}');
    print('[FILE SERVER] File: $fileName');
    print('[FILE SERVER] Size: $fileSize bytes');
    print('[FILE SERVER] SHA256: $hash');
    print('═══════════════════════════════════════════════');

    _fileServer!.listen((request) {
      _serveFile(request, file, authToken);
    });

    _indexFile(hash, file.absolute.path);

    _senderUserId = senderUserId;

    _sharedFileMetadata = FileMetadata(
      fileId: fileId,
      fileName: fileName,
      fileSize: fileSize,
      sha256Hash: hash,
      transferPort: _transferPort!,
      senderUserId: senderUserId,
      senderName: senderName,
      senderIp: senderIp,
      authToken: authToken,
    );

    _lastAvailableMetadata = _sharedFileMetadata;
    final jsonPayload = _sharedFileMetadata!.toJson();
    print('[METADATA SENT]');
    print('  JSON: $jsonPayload');
    print('  senderIp: ${jsonPayload['senderIp']}');
    print('  transferPort: ${jsonPayload['transferPort']}');

    onSendMessage?.call({
      'type': 'FILE_METADATA',
      'payload': jsonPayload,
    });

    notifyListeners();
    return _sharedFileMetadata!;
  }

  void _serveFile(HttpRequest request, File file, String authToken) {
    final clientIp = request.connectionInfo?.remoteAddress.address ?? 'unknown';
    print('[SERVER REQUEST]');
    print('  Client: $clientIp');
    print('  URI: ${request.uri}');

    final token = request.uri.queryParameters['token'];
    if (token != authToken) {
      print('[SERVER REQUEST REJECTED] Invalid or missing token: $token');
      request.response.statusCode = HttpStatus.forbidden;
      request.response.write('Forbidden: Invalid download token');
      request.response.close();
      return;
    }

    final length = file.lengthSync();
    request.response.headers.set('Content-Type', 'application/octet-stream');
    request.response.headers.set(
      'Content-Disposition',
      'attachment; filename="${file.uri.pathSegments.last}"',
    );
    request.response.headers.set('Content-Length', length.toString());
    request.response.headers.set('Accept-Ranges', 'bytes');

    request.response.statusCode = HttpStatus.ok;
    request.response.done.then((_) {
      print('[SERVER RESPONSE]');
      print('  Status: ${request.response.statusCode}');
      print('  Content-Length: $length');
    }).catchError((Object e, StackTrace s) {
      print('[SERVER RESPONSE ERROR]');
      print('  Error: $e');
      print('  Stack: $s');
    });

    file.openRead().pipe(request.response).catchError((Object e, StackTrace s) {
      print('[SERVER PIPE ERROR]');
      print('  Error: $e');
      print('  Stack: $s');
    });
  }

  Future<void> stopSharing() async {
    await _closeFileServer();
    _sharedFileMetadata = null;
    _transferPort = null;
    _senderUserId = null;
    notifyListeners();
  }

  Future<void> _closeFileServer() async {
    await _fileServer?.close(force: true);
    _fileServer = null;
  }

  void receiveMetadata(FileMetadata metadata) {
    print('[METADATA RECEIVED]');
    print('  JSON: ${metadata.toJson()}');
    print('  senderIp: ${metadata.senderIp}');
    print('  transferPort: ${metadata.transferPort}');
    _pendingMetadata = metadata;
    notifyListeners();
  }

  void clearPendingMetadata() {
    _pendingMetadata = null;
    notifyListeners();
  }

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
    return '${dir.path}/$cleanFileName';
  }

  Future<bool> fileExistsLocally(String sha256Hash) async =>
      await localPathFor(sha256Hash) != null;

  void handleRoomMessage(Map<String, dynamic> message) {
    final type = message['type'] as String?;
    final payload = message['payload'] as Map<String, dynamic>?;
    if (type == null || payload == null) return;

    if (type == 'FILE_METADATA') {
      print('[HANDLE ROOM MESSAGE] type=FILE_METADATA');
      try {
        final metadata = FileMetadata.fromJson(payload);
        receiveMetadata(metadata);
        _autoDownloadIfNeeded(metadata);
      } catch (e, s) {
        print('[HANDLE ROOM MESSAGE ERROR]');
        print('  Error: $e');
        print('  Stack: $s');
      }
    } else if (type == 'FILE_TRANSFER_STATUS') {
      print('[HANDLE ROOM MESSAGE] type=FILE_TRANSFER_STATUS');
      final fileId = payload['fileId'] as String?;
      final success = payload['success'] as bool? ?? false;
      final error = payload['error'] as String?;
      final senderUserId = payload['senderUserId'] as String?;
      final receiverUserId = payload['receiverUserId'] as String?;
      final alreadyHas = payload['alreadyHas'] as bool? ?? false;

      if (fileId != null && senderUserId != null) {
        if (senderUserId != _senderUserId) {
          print('  Ignoring — this device is not the sender (ours=$_senderUserId)');
        } else {
          print('  Transfer result: fileId=$fileId success=$success error=$error alreadyHas=$alreadyHas');
          _downloadManager.recordTransferResult(TransferResult(
            receiverUserId: receiverUserId ?? senderUserId,
            receiverName: receiverUserId ?? senderUserId,
            fileId: fileId,
            success: success,
            alreadyHas: alreadyHas,
            error: error,
          ));
          notifyListeners();
        }
      }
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
    } on SocketException catch (e) {
      print('[CONNECTION TEST] FAILED: SocketException');
      print('  Message: ${e.message}');
      print('  OS Error: ${e.osError}');
      print('  Address: ${e.address}');
      print('  Port: ${e.port}');
    } on TimeoutException catch (e) {
      print('[CONNECTION TEST] FAILED: Timeout');
      print('  Duration: ${e.duration}');
      print('  Message: ${e.message}');
    } on HttpException catch (e) {
      print('[CONNECTION TEST] FAILED: HttpException');
      print('  Message: ${e.message}');
      print('  URI: ${e.uri}');
    } catch (e, s) {
      print('[CONNECTION TEST] FAILED: Unexpected error');
      print('  Type: ${e.runtimeType}');
      print('  Error: $e');
      print('  Stack: $s');
    }
  }

  Future<void> startDownload({
    required String host,
    required FileMetadata metadata,
    String? savePath,
  }) async {
    savePath ??= await _savePathFor(metadata);
    final finalPath = savePath;

    print('═══════════════════════════════════════════════');
    print('[DOWNLOAD START]');
    print('  Host: $host');
    print('  Port: ${metadata.transferPort}');
    print('  File: ${metadata.fileName}');
    print('  Size: ${metadata.fileSize} bytes');
    print('  Save path: $finalPath');
    print('  Expected SHA256: ${metadata.sha256Hash}');
    print('═══════════════════════════════════════════════');

    final downloadStart = DateTime.now();

    final task = DownloadTask(
      fileId: metadata.fileId,
      fileName: metadata.fileName,
      totalBytes: metadata.fileSize,
      startTime: downloadStart,
    );
    _downloadManager.addTask(task);
    _pendingMetadata = null;

    try {
      _downloadManager.markDownloading(metadata.fileId);
      notifyListeners();

      final tokenQuery = metadata.authToken != null ? '?token=${metadata.authToken}' : '';
      final url = 'http://$host:${metadata.transferPort}/$tokenQuery';
      print('[HTTP REQUEST] $url');

      final client = HttpClient();
      HttpClientRequest request;
      try {
        request = await client.getUrl(Uri.parse(url));
      } catch (e, s) {
        print('[HTTP REQUEST ERROR] Failed to create request');
        print('  URL: $url');
        print('  Error: $e');
        print('  Type: ${e.runtimeType}');
        print('  Stack: $s');
        rethrow;
      }

      HttpClientResponse response;
      try {
        response = await request.close();
      } catch (e, s) {
        print('[HTTP CLOSE ERROR] Failed to close request / receive response');
        print('  URL: $url');
        print('  Error: $e');
        print('  Type: ${e.runtimeType}');
        print('  Stack: $s');
        rethrow;
      }

      print('[DOWNLOAD RESPONSE]');
      print('  Status: ${response.statusCode}');
      print('  Content-Length: ${response.contentLength}');
      print('  Headers: ${response.headers}');

      if (response.statusCode != HttpStatus.ok) {
        print('[DOWNLOAD FAILED] HTTP ${response.statusCode}');
        client.close(force: true);
        throw HttpException(
          'Server returned HTTP ${response.statusCode}',
          uri: Uri.parse(url),
        );
      }

      try {
        await _saveResponseToFile(
          response: response,
          savePath: finalPath,
          fileId: metadata.fileId,
          expectedHash: metadata.sha256Hash,
        );
      } catch (e, s) {
        print('[SAVE TO FILE ERROR]');
        print('  Error: $e');
        print('  Type: ${e.runtimeType}');
        print('  Stack: $s');
        client.close(force: true);
        rethrow;
      }

      client.close(force: true);

      final elapsed = DateTime.now().difference(downloadStart);
      final task = _downloadManager.getTask(metadata.fileId);
      if (task != null) task.elapsed = elapsed;

      _downloadManager.completeTask(metadata.fileId);
      _indexFile(metadata.sha256Hash, File(finalPath).absolute.path);
      _lastAvailableMetadata = metadata;
      _sendTransferStatus(metadata, true, null);
      notifyListeners();

      print('[DOWNLOAD COMPLETED]');
      print('  File saved to: $finalPath');
      print('  Hash verification: passed');
      print('  Time taken: ${elapsed.inMilliseconds}ms');
    } catch (e, s) {
      print('[DOWNLOAD FAILED]');
      print('  Error: $e');
      print('  Type: ${e.runtimeType}');
      print('  Stack: $s');
      print('  Host: $host');
      print('  Port: ${metadata.transferPort}');

      _downloadManager.failTask(metadata.fileId, e.toString());
      _sendTransferStatus(metadata, false, e.toString());
      notifyListeners();
    }
  }

  void _sendTransferStatus(FileMetadata metadata, bool success, String? error, {bool alreadyHas = false}) {
    print('[SEND TRANSFER STATUS] fileId=${metadata.fileId} success=$success error=$error alreadyHas=$alreadyHas');
    onSendMessage?.call({
      'type': 'FILE_TRANSFER_STATUS',
      'payload': {
        'fileId': metadata.fileId,
        'senderUserId': metadata.senderUserId,
        'receiverUserId': _localUserId,
        'success': success,
        'alreadyHas': alreadyHas,
        // ignore: use_null_aware_elements
        if (error != null) 'error': error,
      },
    });
  }

  Future<void> _saveResponseToFile({
    required HttpClientResponse response,
    required String savePath,
    required String fileId,
    required String expectedHash,
  }) async {
    final file = File(savePath);
    final parent = file.parent;
    if (!await parent.exists()) {
      await parent.create(recursive: true);
    }
    final sink = file.openWrite();
    int received = 0;
    int lastLoggedPercent = -1;
    final totalBytes = response.contentLength;

    print('[PROGRESS] Starting file write to $savePath (total: $totalBytes bytes)');

    try {
      await for (final chunk in response) {
        sink.add(chunk);
        received += chunk.length;
        _downloadManager.updateProgress(fileId, received);

        if (totalBytes > 0) {
          final percent = (received * 100 ~/ totalBytes);
          if (percent >= lastLoggedPercent + 5) {
            lastLoggedPercent = percent;
            print('[PROGRESS] $percent% ($received / $totalBytes bytes)');
            notifyListeners();
          }
        } else {
          // contentLength unknown — log every 1 MiB
          if (received % (1024 * 1024) < 32768) {
            print('[PROGRESS] $received bytes written');
            notifyListeners();
          }
        }
      }
    } catch (e, s) {
      await sink.close();
      await file.delete();
      print('[PROGRESS ERROR]');
      print('  Received $received bytes before error');
      print('  Error: $e');
      print('  Stack: $s');
      rethrow;
    }

    await sink.close();
    print('[PROGRESS] Write complete: $received bytes written');

    final bytes = await file.readAsBytes();
    final hash = sha256.convert(bytes).toString();

    print('[HASH VERIFICATION] expected=$expectedHash actual=$hash');

    if (hash != expectedHash) {
      await file.delete();
      print('[HASH VERIFICATION FAILED] Deleting file $savePath');
      throw Exception('SHA256 mismatch: expected $expectedHash, got $hash');
    }
  }

  Future<void> _autoDownloadIfNeeded(FileMetadata metadata) async {
    print('[AUTO DOWNLOAD CHECK] fileId=${metadata.fileId} fileName=${metadata.fileName}');

    if (metadata.senderIp == null) {
      print('[DIAGNOSTIC] senderIp is null — will use fallback');
    }

    final exists = await fileExistsLocally(metadata.sha256Hash);
    if (exists) {
      print('[AUTO DOWNLOAD SKIP] File already exists locally (SHA256 match)');
      _lastAvailableMetadata = metadata;
      notifyListeners();
      _sendTransferStatus(metadata, true, null, alreadyHas: true);
      return;
    }

    final ip = metadata.senderIp ?? '127.0.0.1';
    if (metadata.senderIp == null) {
      print('[DIAGNOSTIC] Using fallback IP: $ip');
    } else {
      print('[DIAGNOSTIC] Using senderIp: $ip');
    }

    print('[AUTO DOWNLOAD] Starting download from $ip:${metadata.transferPort}');

    try {
      await startDownload(host: ip, metadata: metadata);
    } catch (e, s) {
      print('[AUTO DOWNLOAD ERROR]');
      print('  Error: $e');
      print('  Stack: $s');
    }
  }
}
