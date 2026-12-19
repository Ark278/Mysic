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
import 'package:room_manager/services/download_manager.dart';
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
  Device(this.name, this.storage) : svc = RoomService() {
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
  test(
      '8. sharing a second file while the first is mid-download: first '
      'download should still complete', () async {
    final host = await h.host();
    final a = await h.client('a');
    await waitUntil(() => _sameUsers([host, a], 2), reason: '2 users');

    final big = await h.randomFile('big.bin', 50 * 1024 * 1024, seed: 11);
    final small = await h.randomFile('small.bin', 64 * 1024, seed: 12);

    final m1 = await host.svc.shareFile(big);
    // Trigger 2nd share as soon as the client has started receiving bytes.
    final midDownload = Completer<void>();
    void onDm() {
      final t = a.dm.getTask(m1.fileId);
      if (t != null && t.receivedBytes > 0 && t.receivedBytes < t.totalBytes &&
          !midDownload.isCompleted) {
        midDownload.complete();
      }
    }

    a.dm.addListener(onDm);
    await midDownload.future.timeout(const Duration(seconds: 10));
    a.dm.removeListener(onDm);
    final m2 = await host.svc.shareFile(small);

    await waitUntil(
        () =>
            host.dm.getTransferResults(m1.fileId).isNotEmpty &&
            host.dm.getTransferResults(m2.fileId).isNotEmpty,
        timeout: const Duration(seconds: 20),
        reason: 'results for both files');
    final r1 = host.dm.getTransferResults(m1.fileId).single;
    final r2 = host.dm.getTransferResults(m2.fileId).single;
    print('[SCENARIO 8] big: success=${r1.success} error=${r1.error}; '
        'small: success=${r2.success}');
    expect(r2.success, isTrue);
    expect(r1.success, isTrue,
        reason: 'first transfer was aborted: ${r1.error}');
  },
      timeout: const Timeout(Duration(seconds: 60)),
      skip: 'BUG: FileTransferService.shareFile() calls _closeFileServer() '
          '(HttpServer.close(force: true)) on entry, killing in-flight '
          'downloads of the previous share; receivers get a truncated stream, '
          'delete the partial file and report success=false.');

  test('8b. (documenting) second share mid-download aborts the first', () async {
    final host = await h.host();
    final a = await h.client('a');
    await waitUntil(() => _sameUsers([host, a], 2), reason: '2 users');

    final big = await h.randomFile('big.bin', 50 * 1024 * 1024, seed: 11);
    final small = await h.randomFile('small.bin', 64 * 1024, seed: 12);
    final m1 = await host.svc.shareFile(big);
    final midDownload = Completer<void>();
    void onDm() {
      final t = a.dm.getTask(m1.fileId);
      if (t != null && t.receivedBytes > 0 && t.receivedBytes < t.totalBytes &&
          !midDownload.isCompleted) {
        midDownload.complete();
      }
    }

    a.dm.addListener(onDm);
    await midDownload.future.timeout(const Duration(seconds: 10));
    a.dm.removeListener(onDm);
    final m2 = await host.svc.shareFile(small);

    await waitUntil(
        () =>
            host.dm.getTransferResults(m1.fileId).isNotEmpty &&
            host.dm.getTransferResults(m2.fileId).isNotEmpty,
        timeout: const Duration(seconds: 20),
        reason: 'results for both files');
    final r1 = host.dm.getTransferResults(m1.fileId).single;
    print('[SCENARIO 8b] big transfer: success=${r1.success} '
        'error=${r1.error}; task=${a.dm.getTask(m1.fileId)?.status}');
    expect(r1.success, isFalse);
    expect(a.dm.getTask(m1.fileId)!.status, DownloadStatus.failed);
    expect(File('${a.storage.path}/big.bin').existsSync(), isFalse);
    expect(host.dm.getTransferResults(m2.fileId).single.success, isTrue);
  }, timeout: const Timeout(Duration(seconds: 60)));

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
}
