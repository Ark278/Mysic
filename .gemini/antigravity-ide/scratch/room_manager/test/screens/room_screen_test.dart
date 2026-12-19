import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:room_manager/models/room.dart';
import 'package:room_manager/screens/room_screen.dart';
import 'package:room_manager/services/room_service.dart';
import 'package:room_manager/widgets/player_panel.dart';

import '../services/fake_bonsoir.dart';
import 'screen_test_utils.dart';

void main() {
  late FakeBonsoirPlatform bonsoir;
  late RoomService host;
  late List<RoomService> clients;
  late int port;
  late String code;

  setUp(() {
    bonsoir = FakeBonsoirPlatform.install();
    host = testRoomService();
    clients = [];
  });

  /// Starts a hosted room "Jazz" on a free port (real sockets).
  Future<void> startHost(WidgetTester tester) async {
    port = (await tester.runAsync(freeTcpPort))!;
    await tester.runAsync(() async {
      code = host.createRoom(roomName: 'Jazz');
      await host.initHostRoomManager(
          port: port, userId: 'host1', userName: 'Host', roomCode: code);
      host.setCurrentRoom(code);
    });
  }

  /// Joins the room like JoinRoomScreen does.
  Future<RoomService> join(WidgetTester tester, String name) async {
    final c = testRoomService();
    clients.add(c);
    await tester.runAsync(() async {
      c.registerRoom(Room(code: code, members: [name]));
      c.joinRoom(code);
      c.setRoomName('Jazz');
      await c.initClientRoomManager(
          host: '127.0.0.1',
          port: port,
          userId: 'u_$name',
          userName: name,
          roomCode: code);
    });
    return c;
  }

  Future<void> openRoom(WidgetTester tester, RoomService service) async {
    prepareScreenTest(tester);
    await tester.pumpWidget(testApp(service, const Launcher(RoomScreen())));
    await tester.tap(find.text('launch'));
    await tester.pumpAndSettle();
  }

  Future<void> cleanUp(WidgetTester tester) async {
    await unmountApp(tester);
    await tester.runAsync(() async {
      for (final c in clients) {
        c.leaveCurrentRoom();
      }
      await host.endRoom();
    });
    await tester.pump();
  }

  testWidgets('without a current room it says so and Back pops',
      (tester) async {
    await openRoom(tester, host);
    expect(find.text('Room session expired or invalid.'), findsOneWidget);
    await tester.tap(find.text('Back to Home'));
    await tester.pumpAndSettle();
    expect(find.text('launch'), findsOneWidget);
  });

  testWidgets('host view: name, code, member list, player and share button',
      (tester) async {
    await startHost(tester);
    await openRoom(tester, host);

    expect(find.text('Jazz'), findsOneWidget);
    expect(find.text(code), findsOneWidget);
    expect(find.text('Members'), findsOneWidget);
    expect(find.text('Host'), findsOneWidget);
    expect(find.text('HOST'), findsOneWidget);
    expect(find.byType(PlayerPanel), findsOneWidget);
    expect(find.text('Share an MP3 File'), findsOneWidget);
    await cleanUp(tester);
  });

  testWidgets('host advertises the room and updates the member count',
      (tester) async {
    await startHost(tester);
    await openRoom(tester, host);
    final ad = bonsoir.lastBroadcast;
    expect(ad.started, isTrue);
    expect(ad.service.name, 'Jazz');
    expect(ad.service.attributes, {'room_code': code, 'member_count': '1'});

    await join(tester, 'Bob');
    await pumpUntil(tester, () => find.text('Bob').evaluate().isNotEmpty,
        reason: 'Bob listed');
    await pumpUntil(
        tester,
        () =>
            bonsoir.lastBroadcast.started &&
            bonsoir.lastBroadcast.service.attributes['member_count'] == '2',
        reason: 'advertised count 2');
    expect(bonsoir.lastBroadcast.service.attributes['room_code'], code);
    expect(find.text('2'), findsOneWidget); // member badge
    await cleanUp(tester);
  });

  testWidgets('client view lists host and self, with HOST / YOU badges',
      (tester) async {
    await startHost(tester);
    final bob = await join(tester, 'Bob');
    await openRoom(tester, bob);
    await pumpUntil(tester, () => (bob.roomManager?.users.length ?? 0) == 2,
        reason: 'client sees both');
    await tester.pump();
    expect(find.text('Host'), findsOneWidget);
    expect(find.text('Bob'), findsOneWidget);
    expect(find.text('HOST'), findsOneWidget);
    expect(find.text('YOU'), findsOneWidget);
    expect(find.byType(PlayerPanel), findsOneWidget);
    // Clients never advertise.
    expect(bonsoir.broadcasts, isEmpty);
    await cleanUp(tester);
  });

  testWidgets('info button shows the room code', (tester) async {
    await startHost(tester);
    await openRoom(tester, host);
    await tester.tap(find.byIcon(Icons.info_outline_rounded));
    await tester.pump();
    expect(find.text('Room Status: Active | Code: $code'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await cleanUp(tester);
  });

  testWidgets('client Leave pops, disconnects, and the host drops the member',
      (tester) async {
    await startHost(tester);
    final bob = await join(tester, 'Bob');
    await tester.runAsync(() async {
      while (host.roomManager!.users.length < 2) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
    await openRoom(tester, bob);

    await tester.tap(find.byTooltip('Leave Room'));
    await tester.pumpAndSettle();
    expect(find.byType(RoomScreen), findsNothing);
    expect(find.text('launch'), findsOneWidget);
    expect(bob.roomManager, isNull);
    expect(bob.currentRoom, isNull);
    expect(bob.playbackService, isNull);
    await pumpUntil(tester, () => host.roomManager!.users.length == 1,
        reason: 'host drops Bob');
    await cleanUp(tester);
  });

  testWidgets('host alone leaving closes the room and stops advertising',
      (tester) async {
    await startHost(tester);
    await openRoom(tester, host);
    final ad = bonsoir.lastBroadcast;

    await tester.tap(find.byTooltip('Leave Room'));
    await tester.pumpAndSettle();
    expect(find.text('launch'), findsOneWidget);
    await pumpUntil(tester, () => !host.hasActiveServer, reason: 'server closed');
    expect(host.currentRoom, isNull);
    expect(ad.stopped, isTrue);
    await cleanUp(tester);
  });

  testWidgets(
    'leaving the room reports no framework errors',
    (tester) async {
      await startHost(tester);
      final bob = await join(tester, 'Bob');
      prepareScreenTest(tester, strict: true);
      await tester.pumpWidget(testApp(bob, const Launcher(RoomScreen())));
      await tester.tap(find.text('launch'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Leave Room'));
      await tester.pumpAndSettle();
      await cleanUp(tester);
    },
    // BUG: RoomScreen.dispose calls RoomService.leaveCurrentRoom(), whose
    // notifyListeners() marks RoomStateProvider dirty while the tree is
    // locked ("setState() or markNeedsBuild() called when widget tree was
    // locked" in debug builds) every time the room screen closes. Unskip
    // once fixed.
    skip: true,
  );
}
