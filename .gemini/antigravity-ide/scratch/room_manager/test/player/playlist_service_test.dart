// The shared playlist over real loopback sockets: one RoomService per device,
// each with its own storage and a fake audio engine.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:room_manager/models/file_metadata.dart';
import 'package:room_manager/player/playback_state.dart';
import 'package:room_manager/player/playlist_service.dart';
import 'package:room_manager/services/room_service.dart';
import 'package:room_manager/sync/clock_sync.dart';
import 'package:room_manager/sync/offset_store.dart';

import 'player_test_utils.dart'
    show FakeAudioBackend, MemoryPersistence, freePort, sleepMs, waitUntil;

const _code = 'LIST42';

void main() {
  late Directory root;
  late int port;
  late List<RoomService> devices;
  late Map<RoomService, FakeAudioBackend> audio;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('playlist_');
    port = await freePort();
    devices = [];
    audio = {};
  });

  tearDown(() async {
    for (final d in devices.reversed) {
      d.leaveCurrentRoom();
      await d.endRoom();
      await d.fileTransferService.stopSharing();
    }
    await sleepMs(30);
    await root.delete(recursive: true);
  });

  RoomService device(String name, int songMs) {
    late final RoomService d;
    d = RoomService(
      audioBackendFactory: () => audio[d] =
          FakeAudioBackend(monotonicEpochClock(), fileDurationMs: songMs),
      offsetStore: OffsetStore(persistence: MemoryPersistence()),
    );
    d.fileTransferService.customStoragePath = '${root.path}/$name';
    devices.add(d);
    return d;
  }

  Future<RoomService> startHost({int songMs = 60000}) async {
    final d = device('host', songMs);
    await d.initHostRoomManager(
        port: port, userId: 'u_host', userName: 'Host', roomCode: _code);
    return d;
  }

  Future<RoomService> join(String name, {int songMs = 60000}) async {
    final d = device(name, songMs);
    await d.initClientRoomManager(
        host: '127.0.0.1',
        port: port,
        userId: 'u_$name',
        userName: name,
        roomCode: _code);
    await waitUntil(() => devices.first.roomManager!.hasUserId('u_$name'));
    return d;
  }

  Future<FileMetadata> share(RoomService d, String name,
      {int size = 2000}) async {
    final f = File('${root.path}/src_${devices.indexOf(d)}/$name.mp3');
    await f.parent.create();
    await f.writeAsBytes(List.generate(size, (i) => (i * name.hashCode) & 255));
    return d.shareFile(f);
  }

  List<String> names(RoomService d) =>
      [for (final m in d.playlist!.items) m.fileName.replaceAll('.mp3', '')];

  Future<void> sameEverywhere(List<String> expected) => waitUntil(
      () => devices.every((d) =>
          d.playlist != null && names(d).join() == expected.join()),
      reason: 'everyone has $expected, got ${devices.map(names)}');

  Future<void> haveFiles(RoomService d, int n) => waitUntil(
      () => d.playlist!.items.where(d.playlist!.isOnThisPhone).length == n,
      reason: '$n songs downloaded');

  PlaylistService list(RoomService d) => d.playlist!;
  PlaybackState state(RoomService d) => d.playbackService!.state;

  /// Host and guest a with songs A, B, C, all downloaded.
  Future<(RoomService, RoomService, List<String>)> threeSongs(
      {int songMs = 60000}) async {
    final host = await startHost(songMs: songMs);
    final a = await join('a', songMs: songMs);
    final hashes = [
      for (final n in ['A', 'B', 'C']) (await share(host, n)).sha256Hash,
    ];
    await sameEverywhere(['A', 'B', 'C']);
    await haveFiles(a, 3);
    return (host, a, hashes);
  }

  test('songs shared by anyone land in one list, equal on every phone',
      () async {
    final host = await startHost();
    final a = await join('a');
    final b = await join('b');
    await share(host, 'A');
    await sameEverywhere(['A']);
    await share(a, 'B');
    await sameEverywhere(['A', 'B']);
    await share(b, 'C');
    await sameEverywhere(['A', 'B', 'C']);
    expect(list(a).items, list(host).items);
    expect(list(b).items, list(host).items);
    for (final d in devices) {
      await haveFiles(d, 3);
    }

    // The same file again is not a second song, whoever shares it.
    await share(b, 'A');
    await share(host, 'A');
    await sleepMs(150);
    await sameEverywhere(['A', 'B', 'C']);
  });

  test('files shared at the same moment give every phone the same order',
      () async {
    final host = await startHost();
    final a = await join('a');
    final b = await join('b');
    await Future.wait([
      for (final d in [host, a, b])
        for (var i = 0; i < 4; i++) share(d, '${devices.indexOf(d)}$i'),
    ]);
    await waitUntil(() => devices.every((d) => names(d).length == 12));
    expect(names(a), names(host));
    expect(names(b), names(host));
  });

  test('the host reorders and removes for everyone', () async {
    final (host, a, h) = await threeSongs();
    list(host).move(h[2], 0);
    await sameEverywhere(['C', 'A', 'B']);
    list(host).move(h[2], 2);
    await sameEverywhere(['A', 'B', 'C']);

    list(host).play(h[0]);
    list(host).playNext(h[2]);
    await sameEverywhere(['A', 'C', 'B']);
    list(host).play(h[1]);
    list(host).playNext(h[0]);
    await sameEverywhere(['C', 'B', 'A']);

    list(host).remove(h[2]);
    await sameEverywhere(['B', 'A']);
    expect(state(host).trackHash, h[1], reason: 'current song unaffected');
    expect(host.fileTransferService.activeShares.map((s) => s.sha256Hash),
        isNot(contains(h[2])),
        reason: 'a removed song is no longer served');

    // It can be shared again.
    await share(host, 'C');
    await sameEverywhere(['B', 'A', 'C']);
    expect(a.playlist!.canControl, isFalse);
  });

  test('guests cannot change the playlist, not even with a forged message',
      () async {
    final (host, a, h) = await threeSongs();
    final b = await join('b');
    await sameEverywhere(['A', 'B', 'C']);
    list(a).remove(h[0]);
    list(a).move(h[0], 2);
    list(a).play(h[0]);
    a.roomManager!.sendMessage({
      'type': PlayerMessages.playlist,
      'payload': {'items': <Object>[]},
    });
    await sleepMs(150);
    await sameEverywhere(['A', 'B', 'C']);
    expect(names(b), ['A', 'B', 'C']);
    expect(state(host).trackHash, isNull);
  });

  test('next and previous', () async {
    final (host, a, h) = await threeSongs();
    list(host).play(h[0]);
    await waitUntil(() => state(a).isPlaying);
    list(host).next();
    await waitUntil(() => state(a).isPlaying && state(a).trackHash == h[1]);
    list(host).previous();
    await waitUntil(() => state(a).isPlaying && state(a).trackHash == h[0]);

    // Well into a song, "previous" restarts it.
    list(host).play(h[1]);
    await waitUntil(() => state(host).isPlaying);
    host.playbackService!.seek(20000);
    list(host).previous();
    expect(state(host).trackHash, h[1]);
    expect(state(host).pausedAtMs, 0);

    list(host).play(h[2]);
    expect(list(host).hasNext, isFalse);
    list(host).next();
    expect(state(host).trackHash, h[2]);
  });

  test('each song starts by itself, in sync, and the last one stops', () async {
    final (host, a, h) = await threeSongs(songMs: 500);
    await a.playbackService!.offsetStore!.set(10);
    final heard = <String>[];
    host.playbackHub!.roomManager.addMessageHandler((m) {
      if (m['type'] != PlayerMessages.state) return;
      final s = PlaybackState.fromJson(
          (m['payload'] as Map).cast<String, dynamic>());
      if (s.isPlaying && !heard.contains(s.trackHash)) heard.add(s.trackHash!);
    });
    list(host).play(h[0]);
    await waitUntil(() => heard.length == 3,
        timeout: const Duration(seconds: 12), reason: 'three songs');
    expect(heard, h);
    await waitUntil(
        () => state(a).status == PlaybackStatus.paused &&
            state(a).pausedAtMs == 500,
        reason: 'stopped at the end');
    expect(state(a).trackHash, h[2]);
    expect(audio[host]!.playCalls, hasLength(3));
    expect(audio[a]!.playCalls, hasLength(3));
    // The guest's offset carried over to every song.
    expect(a.playbackService!.userOffsetMs, 10);
    // All devices share one thread here, so allow for scheduling noise, and
    // leave out the first start, which also pays for warming up the code.
    final hostClock = host.playbackService!.clock;
    final guestClock = a.playbackService!.clock;
    for (var i = 1; i < 3; i++) {
      final lag = guestClock.toServer(audio[a]!.playCalls[i]) -
          hostClock.toServer(audio[host]!.playCalls[i]);
      expect(lag, inInclusiveRange(10 - 30, 10 + 30), reason: 'song $i');
    }
  });

  test('pausing before the end holds the song', () async {
    final (host, _, h) = await threeSongs(songMs: 500);
    list(host).play(h[0]);
    await waitUntil(() => state(host).isPlaying);
    host.playbackService!.pause();
    await sleepMs(1600);
    expect(state(host).trackHash, h[0]);
    expect(state(host).status, PlaybackStatus.paused);
  });

  test('removing the current song moves on, or stops after the last',
      () async {
    final (host, a, h) = await threeSongs();
    list(host).play(h[1]);
    await waitUntil(() => state(a).isPlaying);
    list(host).remove(h[1]);
    await waitUntil(() => state(a).isPlaying && state(a).trackHash == h[2]);
    host.playbackService!.pause();
    list(host).remove(h[2]);
    await waitUntil(() => state(a).trackHash == null);
    await sameEverywhere(['A']);
    expect(state(a).status, PlaybackStatus.idle);
  });

  test('someone who joins later gets the list, the songs and the music',
      () async {
    final (host, _, h) = await threeSongs();
    list(host).play(h[1]);
    await waitUntil(() => state(host).isPlaying);
    final late_ = await join('late');
    await sameEverywhere(['A', 'B', 'C']);
    await haveFiles(late_, 3);
    // The current song was downloaded first.
    expect(
        late_.fileTransferService.downloadManager.tasks.values.first.fileName,
        'B.mp3');
    await waitUntil(() => audio[late_]!.playing, reason: 'music plays');
  });

  test('songs of someone who left can still be downloaded', () async {
    final host = await startHost();
    final a = await join('a');
    await share(a, 'A');
    await sameEverywhere(['A']);
    await haveFiles(host, 1);
    a.leaveCurrentRoom();
    devices.remove(a);
    await waitUntil(() => list(host).items.single.senderUserId == 'u_host');
    final b = await join('b');
    await haveFiles(b, 1);
    expect(names(b), ['A']);
    await a.fileTransferService.stopSharing();
  });

  test('a cancelled download is not restarted by the next change', () async {
    final host = await startHost();
    final a = await join('a');
    final big = await share(host, 'Big', size: 30000000);
    await waitUntil(() =>
        a.fileTransferService.activeDownloadIds.contains(big.transferId));
    await a.fileTransferService.cancelDownload(big.transferId);
    await share(host, 'B');
    await sameEverywhere(['Big', 'B']);
    await haveFiles(a, 1);
    expect(list(a).isOnThisPhone(big), isFalse);
    expect(a.fileTransferService.activeDownloadIds, isEmpty);
    await a.fileTransferService.retryDownload(big.transferId);
    await haveFiles(a, 2);
  });
}
