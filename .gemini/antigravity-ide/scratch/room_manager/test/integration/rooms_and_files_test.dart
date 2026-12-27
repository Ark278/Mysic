// Real-socket integration tests for room management and file sharing.
//
// Each "device" is a RoomService with its own storage directory. All sockets
// run on this machine (host binds 0.0.0.0, clients connect to 127.0.0.1).
//
// Tests that expose real (still open) bugs are marked `skip: 'BUG: ...'`.
// ignore_for_file: avoid_print

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:room_manager/models/file_metadata.dart';
import 'package:room_manager/services/download_manager.dart';
import 'package:room_manager/services/file_transfer_service.dart';
import 'package:room_manager/services/room_manager.dart';
import 'package:room_manager/services/room_service.dart';

const _code = 'ABC123';

Future<int> _freePort() async {
  final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final p = s.port;
  await s.close();
  return p;
}

Future<void> waitUntil(
  bool Function() cond, {
  Duration timeout = const Duration(seconds: 5),
  String reason = 'condition',
}) async {
  final sw = Stopwatch()..start();
  while (!cond()) {
    if (sw.elapsed > timeout) {
      throw TimeoutException('Timed out waiting for $reason');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

/// Returns true if [cond] becomes true within [within]; false otherwise.
Future<bool> becomes(bool Function() cond,
    {Duration within = const Duration(seconds: 2)}) async {
  try {
    await waitUntil(cond, timeout: within);
    return true;
  } on TimeoutException {
    return false;
  }
}

class Device {
  Device(this.name, this.storage) : svc = RoomService(reconnectWindow: const Duration(seconds: 2)) {
    svc.fileTransferService.customStoragePath = storage.path;
  }
  final String name;
  final Directory storage;
  final RoomService svc;
  late String userId;

  RoomManager? get rm => svc.roomManager;
  int get userCount => rm?.users.length ?? 0;
  DownloadManager get dm => svc.fileTransferService.downloadManager;
}

class Harness {
  late Directory root;
  late Directory src;
  late int port;
  final List<Device> devices = [];
  final List<FlutterErrorDetails> flutterErrors = [];
  FlutterExceptionHandler? _prevOnError;

  Future<void> setUp() async {
    root = await Directory.systemTemp.createTemp('rm_it_');
    src = await Directory('${root.path}/src').create();
    port = await _freePort();
    print('[HARNESS] port=$port');
    _prevOnError = FlutterError.onError;
    FlutterError.onError = (d) {
      flutterErrors.add(d);
      print('[FlutterError captured] ${d.exceptionAsString()}');
    };
  }

  Future<void> tearDown() async {
    for (final d in devices) {
      try {
        if (d.rm?.isHost == true) {
          await d.svc.endRoom();
        } else {
          d.svc.disposeRoomManager();
        }
      } catch (_) {}
      try {
        await d.svc.fileTransferService.stopSharing();
      } catch (_) {}
    }
    FlutterError.onError = _prevOnError;
    await Future<void>.delayed(const Duration(milliseconds: 50));
    try {
      await root.delete(recursive: true);
    } catch (_) {}
  }

  Future<Device> _device(String name) async {
    final dir = await Directory('${root.path}/store_$name').create();
    final d = Device(name, dir);
    devices.add(d);
    return d;
  }

  Future<Device> host() async {
    final d = await _device('host');
    d.userId = 'u_host';
    await d.svc.initHostRoomManager(
        port: port, userId: d.userId, userName: 'Host', roomCode: _code);
    return d;
  }

  Future<Device> client(String name, {String code = _code}) async {
    final d = await _device(name);
    d.userId = 'u_$name';
    await d.svc.initClientRoomManager(
        host: '127.0.0.1',
        port: port,
        userId: d.userId,
        userName: name,
        roomCode: code);
    return d;
  }

  Future<File> randomFile(String name, int size, {int seed = 1}) async {
    final r = Random(seed);
    final bytes = Uint8List(size);
    for (var i = 0; i < size; i++) {
      bytes[i] = r.nextInt(256);
    }
    final f = File('${src.path}/$name');
    await f.writeAsBytes(bytes, flush: true);
    return f;
  }
}

String _sha(List<int> b) => sha256.convert(b).toString();

bool _sameUsers(List<Device> ds, int n) =>
    ds.every((d) => d.userCount == n);

void main() {
  late Harness h;

  setUp(() async {
    h = Harness();
    await h.setUp();
  });

  tearDown(() async {
    await h.tearDown();
  });

  // ─────────────────────────────── 1 ───────────────────────────────
  test('1. host + 2 clients: everyone sees 3 users, exactly one host', () async {
    final host = await h.host();
    final a = await h.client('a');
    final b = await h.client('b');

    await waitUntil(() => _sameUsers([host, a, b], 3), reason: '3 users');

    for (final d in [host, a, b]) {
      final users = d.rm!.users;
      expect(users.map((u) => u.id).toSet(), {'u_host', 'u_a', 'u_b'},
          reason: d.name);
      expect(users.where((u) => u.isHost).length, 1, reason: d.name);
      expect(users.firstWhere((u) => u.isHost).id, 'u_host', reason: d.name);
    }
    expect(host.rm!.isHost, isTrue);
    expect(a.rm!.isHost, isFalse);
    expect(a.rm!.hasConnection, isTrue);
  });

  // ─────────────────────────────── 2 ───────────────────────────────
  test('2. wrong room code is rejected with JOIN_REJECTED and not added',
      () async {
    final host = await h.host();
    final a = await h.client('a');
    await waitUntil(() => _sameUsers([host, a], 2), reason: '2 users');

    // Raw RoomManager so we can observe JOIN_REJECTED.
    final received = <Map<String, dynamic>>[];
    final bad = await RoomManager.createClient(
      host: '127.0.0.1',
      port: h.port,
      userId: 'u_bad',
      userName: 'bad',
      deviceId: 'dev_bad',
      roomCode: 'WRONG1',
    );
    bad.addMessageHandler(received.add);

    await waitUntil(() => received.any((m) => m['type'] == 'JOIN_REJECTED'),
        reason: 'JOIN_REJECTED');
    await waitUntil(() => !bad.hasConnection, reason: 'rejected socket closed');
    expect(host.rm!.hasUserId('u_bad'), isFalse);
    expect(host.userCount, 2);
    expect(a.userCount, 2);
    bad.dispose();
  });

  test('2b. RoomService resets (roomManager == null) after a rejected join',
      () async {
    await h.host();
    final c = await h.client('c', code: 'NOPE99');
    await waitUntil(() => c.rm == null, reason: 'RoomService resets on reject');
    expect(h.flutterErrors, isEmpty);
  });

  // ─────────────────────────────── 3 ───────────────────────────────
  test('3a. client LEAVE_ROOM removes it for everyone', () async {
    final host = await h.host();
    final a = await h.client('a');
    await waitUntil(() => _sameUsers([host, a], 2), reason: '2 users');
    // Raw RoomManager (what RoomScreen._leaveRoom calls).
    final b = await RoomManager.createClient(
        host: '127.0.0.1',
        port: h.port,
        userId: 'u_b',
        userName: 'b',
        deviceId: 'dev_b',
        roomCode: _code);
    await waitUntil(() => b.users.length == 3 && _sameUsers([host, a], 3),
        reason: '3 users');

    b.leaveRoom();
    expect(b.hasConnection, isFalse);
    expect(b.users, isEmpty);

    await waitUntil(() => _sameUsers([host, a], 2), reason: '2 users');
    expect(host.rm!.hasUserId('u_b'), isFalse);
    expect(a.rm!.hasUserId('u_b'), isFalse);
    b.dispose();
  });

  test('3b. client socket drop (no LEAVE_ROOM) removes it for everyone',
      () async {
    final host = await h.host();
    final a = await h.client('a');
    final b = await h.client('b');
    await waitUntil(() => _sameUsers([host, a, b], 3), reason: '3 users');

    // dispose() -> endRoom() closes the socket without sending LEAVE_ROOM.
    b.svc.disposeRoomManager();

    await waitUntil(() => _sameUsers([host, a], 2), reason: '2 users');
    expect(host.rm!.hasUserId('u_b'), isFalse);
    expect(a.rm!.hasUserId('u_b'), isFalse);
  });

  test(
      '3c. RoomManager.leaveRoom() on a client does not trigger a '
      'dispose-during-notifyListeners error', () async {
    final host = await h.host();
    final a = await h.client('a');
    await waitUntil(() => _sameUsers([host, a], 2), reason: '2 users');
    h.flutterErrors.clear();
    a.rm!.leaveRoom();
    await waitUntil(() => a.rm == null, reason: 'a reset');
    // Dispose is deferred to a microtask; let it run.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(h.flutterErrors.map((e) => e.exceptionAsString()).toList(),
        isEmpty);
    await waitUntil(() => _sameUsers([host], 1), reason: 'host back to 1');
  });

  // ─────────────────────────────── 4 ───────────────────────────────
  test('4. same deviceId reconnecting replaces the stale entry', () async {
    final host = await h.host();
    final a = await h.client('a');
    final b = await h.client('b');
    await waitUntil(() => _sameUsers([host, a, b], 3), reason: '3 users');
    final devId = b.svc.deviceId;

    // Reconnect from the same RoomService (same deviceId), same userId.
    await b.svc.initClientRoomManager(
        host: '127.0.0.1',
        port: h.port,
        userId: 'u_b',
        userName: 'b',
        roomCode: _code);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await waitUntil(() => _sameUsers([host, a, b], 3), reason: 'still 3');

    // Reconnect same deviceId with a NEW userId (e.g. app restart).
    await b.svc.initClientRoomManager(
        host: '127.0.0.1',
        port: h.port,
        userId: 'u_b2',
        userName: 'b',
        roomCode: _code);
    await waitUntil(() => host.rm!.hasUserId('u_b2'), reason: 'u_b2 joined');
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await waitUntil(() => _sameUsers([host, a, b], 3), reason: 'still 3');
    expect(host.rm!.hasUserId('u_b'), isFalse);
    expect(host.rm!.users.where((u) => u.deviceId == devId).length, 1);
    expect(a.rm!.users.map((u) => u.id).toSet(), {'u_host', 'u_a', 'u_b2'});
  });

  // ─────────────────────────────── 5 ───────────────────────────────
  test('5. host shares ~2 MB file: both clients auto-download, hashes match',
      () async {
    final host = await h.host();
    final a = await h.client('a');
    final b = await h.client('b');
    await waitUntil(() => _sameUsers([host, a, b], 3), reason: '3 users');

    final f = await h.randomFile('song.mp3', 2 * 1024 * 1024 + 123);
    final srcBytes = await f.readAsBytes();
    final meta = await host.svc.shareFile(f);
    expect(meta.senderIp, host.rm!.hostAddress);

    await waitUntil(() => host.dm.successfulTransfers(meta.fileId) == 2,
        reason: 'host records 2 successful transfers');

    for (final d in [a, b]) {
      final got = File('${d.storage.path}/song.mp3');
      expect(await got.exists(), isTrue, reason: d.name);
      final bytes = await got.readAsBytes();
      expect(_sha(bytes), meta.sha256Hash, reason: d.name);
      expect(bytes, srcBytes, reason: d.name);
      expect(d.dm.getTask(meta.fileId)!.status, DownloadStatus.completed);
    }
    final results = host.dm.getTransferResults(meta.fileId);
    expect(results.map((r) => r.receiverUserId).toSet(), {'u_a', 'u_b'});
    expect(results.every((r) => r.success && !r.alreadyHas), isTrue);
  });

  // ─────────────────────────────── 6 ───────────────────────────────
  test('6. client shares file: host and other client receive it, '
      'sender gets statuses', () async {
    final host = await h.host();
    final a = await h.client('a');
    final b = await h.client('b');
    await waitUntil(() => _sameUsers([host, a, b], 3), reason: '3 users');

    final f = await h.randomFile('from_a.bin', 512 * 1024, seed: 7);
    final srcBytes = await f.readAsBytes();
    final meta = await a.svc.shareFile(f);
    expect(meta.senderIp, isNull, reason: 'client leaves senderIp to host');

    await waitUntil(() => a.dm.successfulTransfers(meta.fileId) == 2,
        reason: 'sender a records 2 successful transfers');

    for (final d in [host, b]) {
      final got = File('${d.storage.path}/from_a.bin');
      expect(await got.exists(), isTrue, reason: '${d.name} has the file');
      expect(await got.readAsBytes(), srcBytes, reason: d.name);
    }
    expect(a.dm.getTransferResults(meta.fileId).map((r) => r.receiverUserId)
        .toSet(), {'u_host', 'u_b'});
    // The non-sender must not record results for someone else's share.
    expect(b.dm.getTransferResults(meta.fileId), isEmpty);
    expect(host.dm.getTransferResults(meta.fileId), isEmpty);
    // Sender should not download its own file.
    expect(a.dm.getTask(meta.fileId), isNull);
  });

  // ─────────────────────────────── 7 ───────────────────────────────
  test('7. re-sharing a file devices already have -> alreadyHas', () async {
    final host = await h.host();
    final a = await h.client('a');
    final b = await h.client('b');
    await waitUntil(() => _sameUsers([host, a, b], 3), reason: '3 users');

    final f = await h.randomFile('again.bin', 256 * 1024, seed: 3);
    final m1 = await host.svc.shareFile(f);
    await waitUntil(() => host.dm.successfulTransfers(m1.fileId) == 2,
        reason: 'first share done');

    final m2 = await host.svc.shareFile(f);
    expect(m2.fileId, isNot(m1.fileId));
    await waitUntil(() => host.dm.alreadyHasCount(m2.fileId) == 2,
        reason: '2 alreadyHas results');
    expect(host.dm.successfulTransfers(m2.fileId), 0);
    expect(a.dm.getTask(m2.fileId), isNull, reason: 'no re-download');
  });

  // ─────────────────────────────── 8 ───────────────────────────────
  /// Shares [file] from [d] and completes once [watcher] has received some,
  /// but not all, of it.
  Future<FileMetadata> shareAndWaitMidDownload(
      Device d, File file, Device watcher) async {
    final midDownload = Completer<void>();
    late FileMetadata meta;
    var shared = false;
    void onDm() {
      if (!shared) return;
      final t = watcher.dm.getTask(meta.fileId);
      if (t != null && t.receivedBytes > 0 &&
          t.receivedBytes < t.totalBytes && !midDownload.isCompleted) {
        midDownload.complete();
      }
    }

    watcher.dm.addListener(onDm);
    try {
      meta = await d.svc.shareFile(file);
      shared = true;
      onDm();
      await midDownload.future.timeout(const Duration(seconds: 10));
    } finally {
      watcher.dm.removeListener(onDm);
    }
    return meta;
  }

  test(
      '8. two shares back-to-back while the first (50 MB) is mid-download: '
      'all complete with correct hashes on all receivers', () async {
    final host = await h.host();
    final a = await h.client('a');
    final b = await h.client('b');
    await waitUntil(() => _sameUsers([host, a, b], 3), reason: '3 users');

    final big = await h.randomFile('big.bin', 50 * 1024 * 1024, seed: 11);
    final small = await h.randomFile('small.bin', 64 * 1024, seed: 12);
    final mid = await h.randomFile('mid.bin', 3 * 1024 * 1024, seed: 13);

    final m1 = await shareAndWaitMidDownload(host, big, a);
    final m2 = await host.svc.shareFile(small);
    final m3 = await host.svc.shareFile(mid);
    expect({m1.transferId, m2.transferId, m3.transferId}.length, 3);

    await waitUntil(
        () => [m1, m2, m3]
            .every((m) => host.dm.successfulTransfers(m.fileId) == 2),
        timeout: const Duration(seconds: 40),
        reason: 'all three transfers succeed on both receivers');

    for (final d in [a, b]) {
      for (final (m, f) in [(m1, big), (m2, small), (m3, mid)]) {
        final got = File('${d.storage.path}/${m.fileName}');
        expect(await sha256OfFile(got), m.sha256Hash,
            reason: '${d.name} ${m.fileName}');
        expect(await got.length(), await f.length());
        final t = d.dm.getTask(m.transferId)!;
        expect(t.status, DownloadStatus.completed);
        expect(t.totalBytes, m.fileSize, reason: 'progress is per transfer');
      }
      expect(Directory(d.storage.path).listSync().where(
          (e) => e.path.endsWith('.part')), isEmpty);
    }
  }, timeout: const Timeout(Duration(seconds: 90)));

  test('8b. one file server per device serves every active share', () async {
    final host = await h.host();
    final a = await h.client('a');
    await waitUntil(() => _sameUsers([host, a], 2), reason: '2 users');
    final ft = host.svc.fileTransferService;
    expect(ft.transferPort, isNull);
    expect(ft.isSharing, isFalse);

    final f1 = await h.randomFile('one.bin', 1024, seed: 1);
    final f2 = await h.randomFile('two.bin', 2048, seed: 2);
    final m1 = await host.svc.shareFile(f1);
    final port = ft.transferPort;
    final m2 = await host.svc.shareFile(f2);

    expect(port, isNotNull);
    expect(ft.transferPort, port, reason: 'server is reused');
    expect(m1.transferPort, port);
    expect(m2.transferPort, port);
    expect(m1.authToken, isNot(m2.authToken), reason: 'per-transfer token');
    expect(m1.transferId, m1.fileId);
    expect(m1.toJson()['transferId'], m1.transferId);
    expect(ft.sharedFileMetadata, m2, reason: 'most recent share');
    expect(ft.activeShares, [m1, m2]);
    expect(ft.lastAvailableMetadata, m2);

    await waitUntil(
        () =>
            host.dm.successfulTransfers(m1.fileId) == 1 &&
            host.dm.successfulTransfers(m2.fileId) == 1,
        reason: 'both delivered');

    await ft.stopSharing();
    expect(ft.isSharing, isFalse);
    expect(ft.transferPort, isNull);
    expect(ft.sharedFileMetadata, isNull);
  });

  // ─────────────────────── 8c–8j. per-transfer ids ───────────────────────
  test('8c. two devices share at the same time: everyone gets both files',
      () async {
    final host = await h.host();
    final a = await h.client('a');
    final b = await h.client('b');
    await waitUntil(() => _sameUsers([host, a, b], 3), reason: '3 users');

    final fh = await h.randomFile('from_host.bin', 4 * 1024 * 1024, seed: 31);
    final fa = await h.randomFile('from_a.bin', 4 * 1024 * 1024, seed: 32);
    final shares = await Future.wait(
        [host.svc.shareFile(fh), a.svc.shareFile(fa)]);
    final mh = shares[0], ma = shares[1];

    await waitUntil(
        () =>
            host.dm.successfulTransfers(mh.fileId) == 2 &&
            a.dm.successfulTransfers(ma.fileId) == 2,
        timeout: const Duration(seconds: 20),
        reason: 'both shares delivered to both other members');

    for (final (d, m) in [(a, mh), (b, mh), (host, ma), (b, ma)]) {
      final got = File('${d.storage.path}/${m.fileName}');
      expect(await sha256OfFile(got), m.sha256Hash,
          reason: '${d.name} ${m.fileName}');
    }
    // Statuses go to the right sender only.
    expect(host.dm.getTransferResults(ma.fileId), isEmpty);
    expect(a.dm.getTransferResults(mh.fileId), isEmpty);
    expect(a.dm.getTransferResults(ma.fileId).map((r) => r.receiverUserId)
        .toSet(), {'u_host', 'u_b'});
  });

  test('8d. stopShare revokes one transfer mid-download; the other '
      'completes; retry of the revoked one fails cleanly', () async {
    final host = await h.host();
    final a = await h.client('a');
    await waitUntil(() => _sameUsers([host, a], 2), reason: '2 users');
    final ft = host.svc.fileTransferService;

    final keep = await h.randomFile('keep.bin', 8 * 1024 * 1024, seed: 41);
    final drop = await h.randomFile('drop.bin', 50 * 1024 * 1024, seed: 42);
    final mKeep = await host.svc.shareFile(keep);
    final mDrop = await shareAndWaitMidDownload(host, drop, a);
    await ft.stopShare(mDrop.transferId);
    expect(ft.isSharingTransfer(mDrop.transferId), isFalse);
    expect(ft.isSharingTransfer(mKeep.transferId), isTrue);
    expect(ft.sharedFileMetadata, mKeep);

    await waitUntil(
        () =>
            host.dm.getTransferResults(mDrop.fileId).isNotEmpty &&
            host.dm.successfulTransfers(mKeep.fileId) == 1,
        timeout: const Duration(seconds: 20),
        reason: 'revoked transfer reported, kept transfer delivered');
    final r = host.dm.getTransferResults(mDrop.fileId).single;
    expect(r.success, isFalse);
    expect(a.dm.getTask(mDrop.transferId)!.status, DownloadStatus.failed);
    expect(File('${a.storage.path}/drop.bin').existsSync(), isFalse);
    expect(File('${a.storage.path}/drop.bin.part').existsSync(), isFalse);
    expect(await sha256OfFile(File('${a.storage.path}/keep.bin')),
        mKeep.sha256Hash);

    // Retrying a revoked transfer gets 404 and fails cleanly.
    await a.svc.fileTransferService.retryDownload(mDrop.transferId);
    final t = a.dm.getTask(mDrop.transferId)!;
    expect(t.status, DownloadStatus.failed);
    expect(t.error, contains('404'));
    expect(File('${a.storage.path}/drop.bin').existsSync(), isFalse);
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('8e. cancelDownload aborts and reports; retryDownload completes it',
      () async {
    final host = await h.host();
    final a = await h.client('a');
    await waitUntil(() => _sameUsers([host, a], 2), reason: '2 users');
    final aft = a.svc.fileTransferService;

    final f = await h.randomFile('cancel_me.bin', 50 * 1024 * 1024, seed: 51);
    final m = await shareAndWaitMidDownload(host, f, a);
    expect(aft.activeDownloadIds, contains(m.transferId));
    await aft.cancelDownload(m.transferId);

    expect(aft.activeDownloadIds, isNot(contains(m.transferId)));
    expect(a.dm.getTask(m.transferId)!.status, DownloadStatus.cancelled);
    expect(File('${a.storage.path}/cancel_me.bin').existsSync(), isFalse);
    expect(File('${a.storage.path}/cancel_me.bin.part').existsSync(), isFalse);
    await waitUntil(() => host.dm.getTransferResults(m.fileId).isNotEmpty,
        reason: 'sender told about the cancel');
    final r = host.dm.getTransferResults(m.fileId).single;
    expect(r.success, isFalse);
    expect(r.error, contains('cancelled'));
    expect(host.svc.fileTransferService.isSharingTransfer(m.transferId),
        isTrue, reason: 'cancel on a receiver does not revoke the share');

    await aft.retryDownload(m.transferId);
    expect(a.dm.getTask(m.transferId)!.status, DownloadStatus.completed);
    expect(await sha256OfFile(File('${a.storage.path}/cancel_me.bin')),
        m.sha256Hash);
    await waitUntil(() => host.dm.successfulTransfers(m.fileId) == 1,
        reason: 'sender sees the retry succeed');
    expect(host.dm.getTransferResults(m.fileId).single.success, isTrue,
        reason: 'latest result per receiver replaces the failure');
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('8f. file server: bad token 403, unknown or revoked id 404', () async {
    final host = await h.host();
    final ft = host.svc.fileTransferService;
    final f = await h.randomFile('guarded.bin', 10 * 1024, seed: 61);
    final m = await host.svc.shareFile(f);
    final port = ft.transferPort!;

    Future<(int, List<int>)> get(String path, [String? token]) async {
      final client = HttpClient();
      try {
        final req = await client.getUrl(Uri(
            scheme: 'http',
            host: '127.0.0.1',
            port: port,
            path: path,
            queryParameters: token == null ? null : {'token': token}));
        final res = await req.close();
        final body = await res.expand((c) => c).toList();
        return (res.statusCode, body);
      } finally {
        client.close(force: true);
      }
    }

    final ok = await get('/${m.transferId}', m.authToken);
    expect(ok.$1, 200);
    expect(_sha(ok.$2), m.sha256Hash);
    expect(FileTransferService.downloadUri('127.0.0.1', m).path,
        '/${m.transferId}');

    expect((await get('/${m.transferId}', 'wrong')).$1, 403);
    expect((await get('/${m.transferId}')).$1, 403);
    expect((await get('/doesnotexist', m.authToken)).$1, 404);
    expect((await get('/', m.authToken)).$1, 200,
        reason: 'legacy /?token= still served');

    await ft.stopShare(m.transferId);
    expect((await get('/${m.transferId}', m.authToken)).$1, 404);
  });

  test('8g. duplicate FILE_METADATA for an in-flight transfer does not '
      'start a second download', () async {
    final host = await h.host();
    final a = await h.client('a');
    await waitUntil(() => _sameUsers([host, a], 2), reason: '2 users');
    final aft = a.svc.fileTransferService;
    final statuses = <Map<String, dynamic>>[];
    final orig = aft.onSendMessage;
    aft.onSendMessage = (msg) {
      if (msg['type'] == 'FILE_TRANSFER_STATUS') statuses.add(msg);
      orig?.call(msg);
    };

    final f = await h.randomFile('dup.bin', 20 * 1024 * 1024, seed: 71);
    final m = await shareAndWaitMidDownload(host, f, a);
    final dup = {
      'type': 'FILE_METADATA',
      'payload': {...m.toJson(), 'senderIp': '127.0.0.1'},
    };
    aft.handleRoomMessage(dup);
    aft.handleRoomMessage(dup);

    await waitUntil(() => host.dm.successfulTransfers(m.fileId) == 1,
        timeout: const Duration(seconds: 20), reason: 'download completes');
    // Again after completion.
    aft.handleRoomMessage(dup);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(statuses.length, 1, reason: 'exactly one download ran');
    expect(statuses.single['payload']['transferId'], m.transferId);
    expect(a.dm.getTask(m.transferId)!.status, DownloadStatus.completed);
    expect(Directory(a.storage.path).listSync().map((e) => e.uri.pathSegments
        .last), ['dup.bin']);
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('8h. same name, different content: both saved, no overwrite',
      () async {
    final host = await h.host();
    final a = await h.client('a');
    await waitUntil(() => _sameUsers([host, a], 2), reason: '2 users');

    Future<File> make(String dir, int seed) async {
      await Directory('${h.src.path}/$dir').create();
      final bytes = Uint8List.fromList(
          List.generate(200 * 1024, (i) => Random(seed).nextInt(256)));
      return File('${h.src.path}/$dir/song.mp3')
        ..writeAsBytesSync(bytes, flush: true);
    }

    final f1 = await make('x', 81);
    final f2 = await make('y', 82);
    final f3 = await make('z', 83);
    final m1 = await host.svc.shareFile(f1);
    final m2 = await host.svc.shareFile(f2);
    final m3 = await host.svc.shareFile(f3);
    expect({m1.sha256Hash, m2.sha256Hash, m3.sha256Hash}.length, 3);
    await waitUntil(
        () => [m1, m2, m3]
            .every((m) => host.dm.successfulTransfers(m.fileId) == 1),
        reason: 'all three delivered');

    final names = Directory(a.storage.path)
        .listSync()
        .map((e) => e.uri.pathSegments.last)
        .toSet();
    expect(names, {'song.mp3', 'song (1).mp3', 'song (2).mp3'});
    final aft = a.svc.fileTransferService;
    final paths = <String>{};
    for (final m in [m1, m2, m3]) {
      final p = (await aft.localPathFor(m.sha256Hash))!;
      expect(await sha256OfFile(File(p)), m.sha256Hash);
      paths.add(p);
    }
    expect(paths.length, 3);
  });

  test('8i. sha256OfFile (streamed) equals sha256 of the bytes', () async {
    for (final size in [0, 1, 65535, 65536, 3 * 1024 * 1024 + 7]) {
      final f = await h.randomFile('h_$size.bin', size, seed: size);
      expect(await sha256OfFile(f), _sha(await f.readAsBytes()),
          reason: 'size $size');
    }
  });

  test('8j. a sender ignores statuses for transfers it did not share',
      () async {
    final host = await h.host();
    final ft = host.svc.fileTransferService;
    ft.handleRoomMessage({
      'type': 'FILE_TRANSFER_STATUS',
      'payload': {
        'fileId': 'notmine',
        'transferId': 'notmine',
        'senderUserId': 'u_host',
        'receiverUserId': 'u_x',
        'success': true,
      },
    });
    expect(host.dm.getTransferResults('notmine'), isEmpty);
  });

  // ─────────────────────────────── 9 ───────────────────────────────
  group('9. message dispatcher', () {
    late Device host, a, b;
    late List<Map<String, dynamic>> hostGot, aGot, bGot;

    setUp(() async {
      host = await h.host();
      a = await h.client('a');
      b = await h.client('b');
      await waitUntil(() => _sameUsers([host, a, b], 3), reason: '3 users');
      hostGot = [];
      aGot = [];
      bGot = [];
      host.rm!.addMessageHandler(hostGot.add);
      a.rm!.addMessageHandler(aGot.add);
      b.rm!.addMessageHandler(bGot.add);
    });

    List<Map<String, dynamic>> of(List<Map<String, dynamic>> l, String t) =>
        l.where((m) => m['type'] == t).toList();

    test('client message is relayed to other clients and delivered to host '
        'handlers, stamped with from; not echoed to sender', () async {
      a.rm!.sendMessage({'type': 'PING_TEST', 'payload': {'n': 1}});
      await waitUntil(
          () =>
              of(hostGot, 'PING_TEST').isNotEmpty &&
              of(bGot, 'PING_TEST').isNotEmpty,
          reason: 'host and b receive PING_TEST');
      expect(of(hostGot, 'PING_TEST').single['from'], 'u_a');
      expect(of(bGot, 'PING_TEST').single['from'], 'u_a');
      expect(of(bGot, 'PING_TEST').single['payload']['n'], 1);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(of(aGot, 'PING_TEST'), isEmpty, reason: 'no echo to sender');
      expect(of(hostGot, 'PING_TEST').length, 1);
      expect(of(bGot, 'PING_TEST').length, 1);
    });

    test('host sendMessage reaches all clients and the host\'s own handlers',
        () async {
      host.rm!.sendMessage({'type': 'PLAYER_PLAY', 'payload': {'n': 2}});
      expect(of(hostGot, 'PLAYER_PLAY').single['from'], 'u_host',
          reason: 'local delivery is synchronous');
      await waitUntil(
          () =>
              of(aGot, 'PLAYER_PLAY').isNotEmpty &&
              of(bGot, 'PLAYER_PLAY').isNotEmpty,
          reason: 'host broadcast reaches both clients');
      expect(of(aGot, 'PLAYER_PLAY').single['from'], 'u_host');
    });

    test('host hook replies to the sender only and consumes the message',
        () async {
      // RoomService also installs the PlaybackHub's hook (CLOCK_*/PLAYER_*),
      // so this test uses its own message types.
      final hookSaw = <String>[];
      host.rm!.addHostHook((sender, msg) {
        if (msg['type'] != 'TEST_PING') return false;
        hookSaw.add(sender);
        host.rm!.sendToClient(sender, {
          'type': 'TEST_PONG',
          'payload': {'t0': msg['payload']['t0'], 'ts': 42},
        });
        return true;
      });

      a.rm!.sendMessage({'type': 'TEST_PING', 'payload': {'t0': 7}});
      await waitUntil(() => of(aGot, 'TEST_PONG').isNotEmpty,
          reason: 'a gets TEST_PONG');
      expect(of(aGot, 'TEST_PONG').single['payload'], {'t0': 7, 'ts': 42});
      expect(hookSaw, ['u_a']);

      // Not relayed, not delivered locally, and the pong went only to a.
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(of(bGot, 'TEST_PING'), isEmpty);
      expect(of(bGot, 'TEST_PONG'), isEmpty);
      expect(of(hostGot, 'TEST_PING'), isEmpty);

      // Messages the hook declines are relayed as usual.
      a.rm!.sendMessage({'type': 'TEST_OTHER', 'payload': {}});
      await waitUntil(
          () =>
              of(bGot, 'TEST_OTHER').isNotEmpty &&
              of(hostGot, 'TEST_OTHER').isNotEmpty,
          reason: 'TEST_OTHER relayed');
    });

    test('several handlers coexist with file transfer; removal works',
        () async {
      final extra = <Map<String, dynamic>>[];
      final remove = b.rm!.addMessageHandler(extra.add);
      final f = await h.randomFile('multi.bin', 64 * 1024, seed: 21);
      final meta = await host.svc.shareFile(f);
      await waitUntil(() => host.dm.successfulTransfers(meta.fileId) == 2,
          reason: 'file transfer still works');
      expect(of(extra, 'FILE_METADATA'), isNotEmpty);
      expect(of(hostGot, 'FILE_METADATA'), isEmpty,
          reason: 'host does not get its own FILE_METADATA');

      remove();
      a.rm!.sendMessage({'type': 'PING_TEST', 'payload': {}});
      await waitUntil(() => of(bGot, 'PING_TEST').isNotEmpty,
          reason: 'b main handler gets it');
      expect(of(extra, 'PING_TEST'), isEmpty);
    });
  });

  // ─────────────────────────── 9c. file index ───────────────────────────
  test('9c. localPathFor: sender -> original path, receivers -> downloaded '
      'path; waitForFile resolves on download', () async {
    final host = await h.host();
    final a = await h.client('a');
    final b = await h.client('b');
    await waitUntil(() => _sameUsers([host, a, b], 3), reason: '3 users');

    final f = await h.randomFile('track.mp3', 300 * 1024, seed: 5);
    final hash = _sha(await f.readAsBytes());
    expect(await a.svc.fileTransferService.localPathFor(hash), isNull);

    final aWait = a.svc.fileTransferService.waitForFile(hash,
        timeout: const Duration(seconds: 10));
    final meta = await host.svc.shareFile(f);
    expect(meta.sha256Hash, hash);

    expect(await host.svc.fileTransferService.localPathFor(hash),
        f.absolute.path);
    expect(await aWait, File('${a.storage.path}/track.mp3').absolute.path);
    await waitUntil(() => host.dm.successfulTransfers(meta.fileId) == 2,
        reason: 'both downloaded');
    expect(await b.svc.fileTransferService.localPathFor(hash),
        File('${b.storage.path}/track.mp3').absolute.path);

    // A fresh service finds an existing file by scanning storage.
    final fresh = Device('fresh', b.storage);
    expect(await fresh.svc.fileTransferService.localPathFor(hash),
        endsWith('/track.mp3'));
    expect(await fresh.svc.fileTransferService.localPathFor('0' * 64),
        isNull);
    // ...and already-available files resolve waitForFile immediately.
    expect(await fresh.svc.fileTransferService.waitForFile(hash),
        endsWith('/track.mp3'));
  });

  test('9d. alreadyHas detection indexes the existing file', () async {
    final host = await h.host();
    final a = await h.client('a');
    await waitUntil(() => _sameUsers([host, a], 2), reason: '2 users');
    final f = await h.randomFile('pre.bin', 32 * 1024, seed: 9);
    final hash = _sha(await f.readAsBytes());
    await f.copy('${a.storage.path}/renamed.bin');

    final meta = await host.svc.shareFile(f);
    await waitUntil(() => host.dm.alreadyHasCount(meta.fileId) == 1,
        reason: 'a already has it');
    expect(await a.svc.fileTransferService.localPathFor(hash),
        endsWith('/renamed.bin'));
  });

  // ─────────────────────────────── 10 ──────────────────────────────
  test('10. host endRoom -> clients notice disconnect and reset', () async {
    final host = await h.host();
    final a = await h.client('a');
    final b = await h.client('b');
    await waitUntil(() => _sameUsers([host, a, b], 3), reason: '3 users');
    final aRm = a.rm!;

    final closing = host.svc.endRoom();
    expect(host.rm, isNull);
    await closing;

    await waitUntil(() => !aRm.hasConnection,
        reason: 'client a RoomManager.hasConnection false');
    await waitUntil(() => a.rm == null && b.rm == null,
        reason: 'clients RoomService reset');
    expect(a.svc.currentRoom, isNull);
    expect(h.flutterErrors, isEmpty);
  });

  test('10b. re-hosting on the same port right after endRoom succeeds',
      () async {
    final host = await h.host();
    // initHostRoomManager() itself calls endRoom() and immediately rebinds.
    for (var i = 0; i < 20; i++) {
      await host.svc.initHostRoomManager(
          port: h.port, userId: 'u_host', userName: 'Host', roomCode: _code);
    }
    expect(host.rm!.isHost, isTrue);
  });

  test('10b2. re-hosting with clients connected: clients are dropped, new '
      'room accepts joins', () async {
    final host = await h.host();
    final a = await h.client('a');
    await waitUntil(() => _sameUsers([host, a], 2), reason: '2 users');
    await host.svc.initHostRoomManager(
        port: h.port, userId: 'u_host', userName: 'Host', roomCode: _code);
    await waitUntil(() => a.rm == null, reason: 'a dropped');
    final b = await h.client('b');
    await waitUntil(() => _sameUsers([host, b], 2), reason: 'b joins new room');
  });

  test('10c. re-hosting the same port right after an awaited endRoom',
      () async {
    final host = await h.host();
    await host.svc.endRoom();
    await host.svc.initHostRoomManager(
        port: h.port, userId: 'u_host', userName: 'Host', roomCode: _code);
    expect(host.rm!.isHost, isTrue);
  });

  // ─────────────────────────────── 11 ──────────────────────────────
  group('11. host leaving ends the room', () {
    test('11a. host leaveCurrentRoom: both clients get ROOM_ENDED, disconnect '
        'and reset with "Host ended the room"', () async {
      final host = await h.host();
      final a = await h.client('a');
      final b = await h.client('b');
      await waitUntil(() => _sameUsers([host, a, b], 3), reason: '3 users');
      final hostRm = host.rm!;
      final clientRms = [a.rm!, b.rm!];
      final delivered = <String>[];
      for (final rm in clientRms) {
        rm.addMessageHandler((m) => delivered.add(m['type'] as String));
      }

      host.svc.leaveCurrentRoom();
      expect(host.rm, isNull);
      expect(host.svc.currentRoom, isNull);
      expect(host.svc.isHost, isFalse);
      expect(host.svc.playbackHub, isNull);
      expect(host.svc.playbackService, isNull);
      expect(host.svc.lastEndReason, isNull);
      expect(hostRm.isHost, isFalse);

      await waitUntil(() => a.rm == null && b.rm == null,
          reason: 'clients reset');
      for (final rm in clientRms) {
        expect(rm.roomEndedReason, 'host_left');
        expect(rm.hasConnection, isFalse);
        expect(rm.users, isEmpty);
      }
      for (final c in [a, b]) {
        expect(c.svc.lastEndReason, 'Host ended the room', reason: c.name);
        expect(RoomService.endReasonHostEnded, 'Host ended the room');
        expect(c.svc.currentRoom, isNull);
        expect(c.svc.playbackService, isNull);
        expect(c.svc.isHost, isFalse);
      }
      // ROOM_ENDED is internal: never handed to player/message handlers.
      expect(delivered, isNot(contains('ROOM_ENDED')));
      expect(RoomManager.internalTypes, contains('ROOM_ENDED'));
      expect(h.flutterErrors, isEmpty);
    });

    test('11b. after the host leaves, its server port is free (rebind works)',
        () async {
      final host = await h.host();
      final a = await h.client('a');
      await waitUntil(() => _sameUsers([host, a], 2), reason: '2 users');
      final hostRm = host.rm!;

      host.svc.leaveCurrentRoom();
      await hostRm.closed;
      final server = await HttpServer.bind(InternetAddress.anyIPv4, h.port);
      await server.close(force: true);
      await waitUntil(() => a.rm == null, reason: 'client reset');
    });

    test('11c. RoomManager.leaveRoom on the host ends the room too', () async {
      final host = await h.host();
      final a = await h.client('a');
      await waitUntil(() => _sameUsers([host, a], 2), reason: '2 users');
      final aRm = a.rm!;

      host.rm!.leaveRoom();
      await waitUntil(() => a.rm == null && host.rm == null,
          reason: 'both reset');
      expect(aRm.roomEndedReason, 'host_left');
      expect(a.svc.lastEndReason, 'Host ended the room');
      expect(host.svc.lastEndReason, isNull);
    });

    test('11d. host dropping without ROOM_ENDED -> "Lost connection to host"',
        () async {
      final host = await h.host();
      final a = await h.client('a');
      final b = await h.client('b');
      await waitUntil(() => _sameUsers([host, a, b], 3), reason: '3 users');
      final aRm = a.rm!;

      // Simulates the host app being killed: sockets close, no ROOM_ENDED.
      await host.rm!.endRoom(notifyClients: false);
      await waitUntil(() => a.rm == null && b.rm == null,
          reason: 'clients reset');
      expect(aRm.roomEndedReason, isNull);
      for (final c in [a, b]) {
        expect(c.svc.lastEndReason, 'Lost connection to host', reason: c.name);
        expect(c.svc.currentRoom, isNull);
      }
    });

    test('11e. a client leaving only removes that member; nobody else is '
        'affected', () async {
      final host = await h.host();
      final a = await h.client('a');
      final b = await h.client('b');
      await waitUntil(() => _sameUsers([host, a, b], 3), reason: '3 users');

      a.svc.leaveCurrentRoom();
      expect(a.rm, isNull);
      expect(a.svc.lastEndReason, isNull);
      await waitUntil(() => _sameUsers([host, b], 2), reason: '2 users');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(host.rm!.isHost, isTrue);
      expect(host.rm!.users.map((u) => u.id).toSet(), {'u_host', 'u_b'});
      expect(b.rm!.hasConnection, isTrue);
      expect(b.svc.lastEndReason, isNull);
      expect(b.rm!.users.firstWhere((u) => u.isHost).id, 'u_host');
      expect(a.svc.lastEndReason, isNull);
    });

    test('11f. a client cannot end the room or take over as host', () async {
      final host = await h.host();
      final a = await h.client('a');
      await waitUntil(() => _sameUsers([host, a], 2), reason: '2 users');

      // A client forging ROOM_ENDED is ignored by the host.
      a.rm!.sendMessage({
        'type': 'ROOM_ENDED',
        'payload': {'reason': 'host_left'},
      });
      // A client joining with the host's deviceId is never host and does not
      // evict the host's entry.
      final imposter = await RoomManager.createClient(
          host: '127.0.0.1',
          port: h.port,
          userId: 'u_imp',
          userName: 'imp',
          deviceId: host.svc.deviceId,
          roomCode: _code);
      await waitUntil(() => _sameUsers([host, a], 3), reason: '3 users');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(host.rm!.isHost, isTrue);
      expect(a.rm!.hasConnection, isTrue);
      final hosts = host.rm!.users.where((u) => u.isHost).toList();
      expect(hosts.map((u) => u.id), ['u_host']);
      expect(a.rm!.users.where((u) => u.isHost).map((u) => u.id), ['u_host']);
      imposter.dispose();
    });

    test('11g. a fresh join after a room ended clears lastEndReason',
        () async {
      final host = await h.host();
      final a = await h.client('a');
      await waitUntil(() => _sameUsers([host, a], 2), reason: '2 users');
      await host.svc.endRoom();
      await waitUntil(() => a.rm == null, reason: 'a reset');
      expect(a.svc.lastEndReason, 'Host ended the room');

      await host.svc.initHostRoomManager(
          port: h.port, userId: 'u_host', userName: 'Host', roomCode: _code);
      await a.svc.initClientRoomManager(
          host: '127.0.0.1',
          port: h.port,
          userId: 'u_a',
          userName: 'a',
          roomCode: _code);
      expect(a.svc.lastEndReason, isNull);
      await waitUntil(() => _sameUsers([host, a], 2), reason: 'rejoined');
    });
  });
}
