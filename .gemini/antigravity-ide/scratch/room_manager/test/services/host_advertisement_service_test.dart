import 'package:flutter_test/flutter_test.dart';
import 'package:room_manager/services/host_advertisement_service.dart';

import 'fake_bonsoir.dart';

void main() {
  late FakeBonsoirPlatform platform;
  late HostAdvertisementService ad;

  setUp(() {
    platform = FakeBonsoirPlatform.install();
    ad = HostAdvertisementService();
  });

  test('start broadcasts name, type, port and TXT attributes', () async {
    await ad.start(name: 'Jazz', roomCode: 'JAZZ01', port: 5000, memberCount: 2);
    final b = platform.lastBroadcast;
    expect(b.initialized, isTrue);
    expect(b.started, isTrue);
    expect(b.service.name, 'Jazz');
    expect(b.service.type, HostAdvertisementService.serviceType);
    expect(b.service.port, 5000);
    expect(b.service.attributes, {'room_code': 'JAZZ01', 'member_count': '2'});
  });

  test('defaults: port 42069 and one member', () async {
    await ad.start(name: 'Jazz', roomCode: 'JAZZ01');
    expect(platform.lastBroadcast.service.port, HostAdvertisementService.defaultPort);
    expect(platform.lastBroadcast.service.attributes['member_count'], '1');
  });

  test('names are not normalized (ignoreNorms)', () async {
    await ad.start(name: 'Jazz Night: Friday!', roomCode: 'JAZZ01');
    expect(platform.lastBroadcast.service.name, 'Jazz Night: Friday!');
  });

  test('updateMemberCount re-broadcasts with the new count, same identity',
      () async {
    await ad.start(name: 'Jazz', roomCode: 'JAZZ01', port: 5000);
    final first = platform.lastBroadcast;
    await ad.updateMemberCount(4);

    expect(first.stopped, isTrue);
    expect(platform.broadcasts, hasLength(2));
    final b = platform.lastBroadcast;
    expect(b.started, isTrue);
    expect(b.service.name, 'Jazz');
    expect(b.service.port, 5000);
    expect(b.service.attributes, {'room_code': 'JAZZ01', 'member_count': '4'});
  });

  test('stop stops the broadcast; later updates do nothing', () async {
    await ad.start(name: 'Jazz', roomCode: 'JAZZ01');
    await ad.stop();
    expect(platform.lastBroadcast.stopped, isTrue);
    await ad.updateMemberCount(3);
    expect(platform.broadcasts, hasLength(1));
  });

  test('updateMemberCount before start does nothing', () async {
    await ad.updateMemberCount(3);
    expect(platform.broadcasts, isEmpty);
  });

  test('starting again replaces the previous broadcast', () async {
    await ad.start(name: 'A', roomCode: 'AAAAAA');
    final first = platform.lastBroadcast;
    await ad.start(name: 'B', roomCode: 'BBBBBB');
    expect(first.stopped, isTrue);
    expect(platform.lastBroadcast.service.name, 'B');
  });

  test('a platform failure is swallowed and leaves nothing advertised',
      () async {
    platform.failInitialize = true;
    await ad.start(name: 'Jazz', roomCode: 'JAZZ01');
    expect(platform.lastBroadcast.started, isFalse);
    platform.failInitialize = false;
    await ad.updateMemberCount(2);
    expect(platform.broadcasts, hasLength(1));
    await ad.stop(); // must not throw
  });
}
