import 'package:flutter_test/flutter_test.dart';
import 'package:room_manager/services/lan_scanner.dart';
import 'package:room_manager/services/room_manager.dart';

void main() {
  test('neighbours are the rest of the /24', () {
    final n = LanScanner.neighbours('192.168.1.20');
    expect(n, hasLength(253));
    expect(n.first, '192.168.1.1');
    expect(n.last, '192.168.1.254');
    expect(n, isNot(contains('192.168.1.20')));
  });

  test('finds a real host, then the next room it opens, over plain '
      'connections', () async {
    // 127.0.0.0/8 is all loopback, so the host answers on every neighbour.
    Future<RoomManager> open(int port, String name) => RoomManager.createHost(
        port: port,
        userId: 'h',
        userName: 'Host',
        deviceId: 'd',
        roomCode: 'ABC123',
        roomName: name);
    const port = 42169;
    final scanner =
        LanScanner(port: port, localAddresses: () async => ['127.0.0.1']);
    expect(await scanner.scan(), isEmpty);

    for (final name in ['First', 'Second']) {
      final host = await open(port, name);
      final rooms = await scanner.scan();
      expect(rooms, hasLength(253));
      expect(rooms.first.name, name);
      expect(rooms.first.roomCode, 'ABC123');
      expect(rooms.first.memberCount, 1);
      await host.endRoom();
      expect(await scanner.scan(), isEmpty);
    }
  });
}
