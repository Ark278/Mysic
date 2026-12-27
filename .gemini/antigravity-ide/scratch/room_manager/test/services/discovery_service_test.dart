import 'dart:async';

import 'package:bonsoir/bonsoir.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:room_manager/models/discovered_room.dart';
import 'package:room_manager/services/discovery_service.dart';

import 'fake_bonsoir.dart';
import 'fake_lan_scanner.dart';

void main() {
  late FakeBonsoirPlatform platform;
  late FakeLanScanner scanner;
  late DiscoveryService discovery;
  late List<List<DiscoveredRoom>> updates;
  late List<Object> errors;
  late StreamSubscription<List<DiscoveredRoom>> sub;

  setUp(() {
    platform = FakeBonsoirPlatform.install();
    scanner = FakeLanScanner();
    discovery = DiscoveryService(
        scanner: scanner, scanInterval: const Duration(milliseconds: 20));
    updates = [];
    errors = [];
    sub = discovery.roomsStream.listen(updates.add, onError: errors.add);
  });

  tearDown(() async {
    await sub.cancel();
    discovery.dispose();
  });

  List<DiscoveredRoom> latest() => updates.last;

  Future<void> emit(BonsoirDiscoveryEvent e) async {
    platform.lastDiscovery.emit(e);
    await pumpEventQueue();
  }

  test('start initializes and starts a discovery for the room service type',
      () async {
    await discovery.start();
    expect(platform.discoveries, hasLength(1));
    expect(platform.lastDiscovery.type, DiscoveryService.serviceType);
    expect(platform.lastDiscovery.started, isTrue);
  });

  test('found service is resolved, then added with its TXT attributes',
      () async {
    await discovery.start();
    await emit(BonsoirDiscoveryServiceFoundEvent(
        service: roomService('Jazz', code: 'JAZZ01', members: 3)));

    expect(platform.lastDiscovery.resolveRequests.single.name, 'Jazz');
    final room = latest().single;
    expect(room.name, 'Jazz');
    expect(room.hostIp, '10.0.0.7');
    expect(room.port, 42069);
    expect(room.roomCode, 'JAZZ01');
    expect(room.memberCount, 3);
  });

  test('unresolvable service is not listed', () async {
    platform.resolveHost = null;
    await discovery.start();
    await emit(BonsoirDiscoveryServiceFoundEvent(service: roomService('Jazz')));
    expect(updates, isEmpty);
    expect(errors, isEmpty);
  });

  test('missing or malformed attributes fall back to empty code / 0 members',
      () async {
    await discovery.start();
    await emit(BonsoirDiscoveryServiceResolvedEvent(
      service: BonsoirService.ignoreNorms(
        name: 'Bare',
        type: DiscoveryService.serviceType,
        port: 1,
        host: '10.0.0.9',
        attributes: const {'member_count': 'lots'},
      ),
    ));
    expect(latest().single.roomCode, '');
    expect(latest().single.memberCount, 0);
  });

  test('resolving the same service twice keeps one entry (latest wins)',
      () async {
    await discovery.start();
    await emit(BonsoirDiscoveryServiceResolvedEvent(
        service: roomService('Jazz', members: 1, host: '10.0.0.7')));
    await emit(BonsoirDiscoveryServiceResolvedEvent(
        service: roomService('Jazz', members: 2, host: '10.0.0.7')));
    expect(latest().single.memberCount, 2);
  });

  test('two rooms are listed side by side', () async {
    await discovery.start();
    await emit(BonsoirDiscoveryServiceResolvedEvent(
        service: roomService('Jazz', host: '10.0.0.7')));
    await emit(BonsoirDiscoveryServiceResolvedEvent(
        service: roomService('Rock', code: 'ROCK01', host: '10.0.0.8')));
    expect(latest().map((r) => r.name), ['Jazz', 'Rock']);
  });

  test('lost removes the room', () async {
    await discovery.start();
    await emit(BonsoirDiscoveryServiceResolvedEvent(
        service: roomService('Jazz', host: '10.0.0.7')));
    await emit(BonsoirDiscoveryServiceResolvedEvent(
        service: roomService('Rock', host: '10.0.0.8')));
    await emit(BonsoirDiscoveryServiceLostEvent(
        service: roomService('Jazz', host: '10.0.0.7')));
    expect(latest().map((r) => r.name), ['Rock']);
  });

  test(
    'lost without a host (unresolved lost event) still removes the room',
    () async {
      await discovery.start();
      await emit(BonsoirDiscoveryServiceResolvedEvent(
          service: roomService('Jazz', host: '10.0.0.7')));
      await emit(BonsoirDiscoveryServiceLostEvent(service: roomService('Jazz')));
      expect(latest(), isEmpty);
    },
  );

  test('updated replaces the room with the new attributes', () async {
    await discovery.start();
    await emit(BonsoirDiscoveryServiceResolvedEvent(
        service: roomService('Jazz', members: 1, host: '10.0.0.7')));
    await emit(BonsoirDiscoveryServiceUpdatedEvent(
        service: roomService('Jazz', members: 4, host: '10.0.0.7')));
    expect(latest().single.memberCount, 4);
  });

  test('emitted lists are unmodifiable snapshots', () async {
    await discovery.start();
    await emit(BonsoirDiscoveryServiceResolvedEvent(
        service: roomService('Jazz', host: '10.0.0.7')));
    expect(() => latest().add(latest().first), throwsUnsupportedError);
  });

  test('stop stops the platform discovery and clears known rooms', () async {
    await discovery.start();
    final first = platform.lastDiscovery;
    await emit(BonsoirDiscoveryServiceResolvedEvent(
        service: roomService('Jazz', host: '10.0.0.7')));
    await discovery.stop();
    expect(first.stopped, isTrue);

    // A fresh scan only lists what it finds itself.
    await discovery.start();
    expect(platform.discoveries, hasLength(2));
    await emit(BonsoirDiscoveryServiceResolvedEvent(
        service: roomService('Rock', host: '10.0.0.8')));
    expect(latest().map((r) => r.name), ['Rock']);
  });

  test('start while running restarts (old discovery stopped)', () async {
    await discovery.start();
    final first = platform.lastDiscovery;
    await discovery.start();
    expect(first.stopped, isTrue);
    expect(platform.lastDiscovery, isNot(same(first)));
    expect(platform.lastDiscovery.started, isTrue);
  });

  test('a platform failure on start is reported on the stream', () async {
    platform.failInitialize = true;
    await discovery.start();
    await pumpEventQueue();
    expect(errors.single, isA<StateError>());
  });

  DiscoveredRoom answering(String name, {int members = 1}) => DiscoveredRoom(
      name: name,
      hostIp: '10.0.0.7',
      port: 42069,
      roomCode: 'ABC123',
      memberCount: members);

  Future<void> waitFor(bool Function() cond) async {
    for (var i = 0; i < 200 && !cond(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(cond(), isTrue);
  }

  test('a room created later is found without mDNS, and dropped when gone',
      () async {
    await discovery.start();
    await waitFor(() => scanner.scans > 1);
    expect(updates, isEmpty);
    scanner.rooms = [answering('Jazz')];
    await waitFor(() => updates.isNotEmpty && latest().length == 1);
    scanner.rooms = [answering('Jazz', members: 2)];
    await waitFor(() => latest().single.memberCount == 2);
    scanner.rooms = [];
    await waitFor(() => latest().isEmpty);
  });

  test('a leftover announcement does not hide the room that is there now',
      () async {
    scanner.rooms = [answering('New')];
    await discovery.start();
    await waitFor(() => updates.isNotEmpty);
    await emit(BonsoirDiscoveryServiceResolvedEvent(
        service: roomService('Old', host: '10.0.0.7')));
    expect(latest().single.name, 'New');
  });

  test('an update without an address adds no room', () async {
    await discovery.start();
    await emit(BonsoirDiscoveryServiceUpdatedEvent(service: roomService('Jazz')));
    expect(updates, isEmpty);
  });

  test('stopping before Android confirms the search still stops it', () async {
    platform.confirmDelay = const Duration(milliseconds: 50);
    await discovery.start();
    await discovery.stop();
    expect(platform.lastDiscovery.stopped, isTrue);
  });
}
