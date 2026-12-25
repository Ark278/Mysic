import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:room_manager/models/room.dart';
import 'package:room_manager/screens/file_picker_screen.dart';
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
    expect(find.text('This room is closed'), findsOneWidget);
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
    expect(find.text('You'), findsOneWidget);
    expect(find.text('Host'), findsOneWidget);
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

  testWidgets('client view lists host and self, marking which one it is',
      (tester) async {
    await startHost(tester);
    final bob = await join(tester, 'Bob');
    await openRoom(tester, bob);
    await pumpUntil(tester, () => (bob.roomManager?.users.length ?? 0) == 2,
        reason: 'client sees both');
    await tester.pump();
    expect(find.text('Host'), findsOneWidget);
    expect(find.text('Bob (you)'), findsOneWidget);
    expect(find.byType(PlayerPanel), findsOneWidget);
    // Clients never advertise.
    expect(bonsoir.broadcasts, isEmpty);
    await cleanUp(tester);
  });

  testWidgets('tapping the room code copies it', (tester) async {
    await startHost(tester);
    await openRoom(tester, host);
    await tester.tap(find.text(code));
    await tester.pump();
    expect(find.text('Room code $code copied'), findsOneWidget);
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
  );

  testWidgets('host Leave ends the room: clients reset with the reason, '
      'advertising stops and the port is released', (tester) async {
    await startHost(tester);
    final bob = await join(tester, 'Bob');
    final amy = await join(tester, 'Amy');
    await pumpUntil(tester, () => host.roomManager!.users.length == 3,
        reason: '3 members');
    await openRoom(tester, host);
    final ad = bonsoir.lastBroadcast;
    final hostRm = host.roomManager!;

    await tester.tap(find.byTooltip('Leave Room'));
    await tester.pumpAndSettle();
    expect(find.text('launch'), findsOneWidget);
    expect(host.roomManager, isNull);
    expect(host.hasActiveServer, isFalse);
    expect(host.playbackHub, isNull);
    expect(host.lastEndReason, isNull);
    expect(ad.stopped, isTrue);
    expect(bonsoir.broadcasts.every((b) => b.stopped || !b.started), isTrue);

    await pumpUntil(tester, () => bob.roomManager == null && amy.roomManager == null,
        reason: 'clients reset');
    expect(bob.lastEndReason, 'Host ended the room');
    expect(amy.lastEndReason, 'Host ended the room');
    expect(bob.currentRoom, isNull);

    await tester.runAsync(() async {
      await hostRm.closed;
      final server = await HttpServer.bind(InternetAddress.anyIPv4, port);
      await server.close(force: true);
    });
    await cleanUp(tester);
  });

  testWidgets('host leaving via back navigation (RoomScreen dispose) ends '
      'the room', (tester) async {
    await startHost(tester);
    final bob = await join(tester, 'Bob');
    await pumpUntil(tester, () => host.roomManager!.users.length == 2,
        reason: '2 members');
    await openRoom(tester, host);

    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();
    await pumpUntil(tester, () => host.roomManager == null, reason: 'ended');
    expect(bonsoir.lastBroadcast.stopped, isTrue);
    await pumpUntil(tester, () => bob.roomManager == null,
        reason: 'client reset');
    expect(bob.lastEndReason, 'Host ended the room');
    await cleanUp(tester);
  });

  testWidgets('client room screen pops home and shows "Host ended the room" '
      'when the host leaves', (tester) async {
    await startHost(tester);
    final bob = await join(tester, 'Bob');
    await openRoom(tester, bob);
    await pumpUntil(tester, () => (bob.roomManager?.users.length ?? 0) == 2,
        reason: 'client sees both');

    await tester.runAsync(() async => host.leaveCurrentRoom());
    await pumpUntil(tester, () => bob.lastEndReason != null,
        reason: 'client notices the end');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(RoomScreen), findsNothing);
    expect(find.text('launch'), findsOneWidget);
    expect(find.text('Host ended the room'), findsOneWidget);
    expect(find.text('This room is closed'), findsNothing);
    await tester.pump(const Duration(seconds: 5));
    await cleanUp(tester);
  });

  testWidgets('the room ending also closes a screen opened on top of it',
      (tester) async {
    await startHost(tester);
    final bob = await join(tester, 'Bob');
    await openRoom(tester, bob);
    await tester.tap(find.text('Share an MP3 File'));
    await tester.pumpAndSettle();
    expect(find.byType(FilePickerScreen), findsOneWidget);

    await tester.runAsync(() async => host.leaveCurrentRoom());
    await pumpUntil(tester, () => bob.lastEndReason != null,
        reason: 'client notices the end');
    await tester.pumpAndSettle();
    expect(find.byType(FilePickerScreen), findsNothing);
    expect(find.byType(RoomScreen), findsNothing);
    expect(find.text('launch'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await cleanUp(tester);
  });

  testWidgets('a shared song is in the playlist; who has it is listed by name',
      (tester) async {
    // flutter_test blocks HttpClient; the guest downloads for real here.
    final overrides = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = overrides);
    await startHost(tester);
    final guest = await join(tester, 'You');
    await tester.runAsync(() async {
      final dir = Directory.systemTemp.createTempSync('room_files_');
      addTearDown(() => dir.deleteSync(recursive: true));
      guest.fileTransferService.customStoragePath = '${dir.path}/guest';
      while (host.roomManager!.users.length < 2) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      final song = await File('${dir.path}/song.mp3').writeAsBytes([1, 2, 3]);
      await host.shareFile(song);
    });
    final guestId = guest.roomManager!.userId;
    await openRoom(tester, host);
    await pumpUntil(
        tester,
        () => host.fileTransferService.downloadManager.allTransferResults
            .isNotEmpty,
        reason: 'the guest has the song');
    expect(find.text('Playlist'), findsOneWidget);
    expect(find.text('song'), findsOneWidget);
    expect(find.text('Play song'), findsOneWidget);
    expect(guest.playlist!.items, host.playlist!.items);

    await tester.ensureVisible(find.byTooltip('Options for song'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Options for song'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Who has it'));
    await tester.pumpAndSettle();
    // Once as a member, once as a receiver.
    expect(find.text('Guest 1'), findsNWidgets(2));
    expect(find.text('Received'), findsOneWidget);
    expect(find.text(guestId), findsNothing);

    await unmountApp(tester);
    await cleanUp(tester);
  });

  testWidgets('client room screen shows "Lost connection to host" when the '
      'host vanishes without ending the room', (tester) async {
    await startHost(tester);
    final bob = await join(tester, 'Bob');
    await openRoom(tester, bob);
    await pumpUntil(tester, () => (bob.roomManager?.users.length ?? 0) == 2,
        reason: 'client sees both');

    await tester
        .runAsync(() => host.roomManager!.endRoom(notifyClients: false));
    await pumpUntil(tester, () => bob.lastEndReason != null,
        reason: 'client notices the end');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(RoomScreen), findsNothing);
    expect(find.text('Lost connection to host'), findsOneWidget);
    expect(bob.lastEndReason, 'Lost connection to host');
    await tester.pump(const Duration(seconds: 5));
    await cleanUp(tester);
  });

  testWidgets('a client leaving itself shows no end-of-room snackbar',
      (tester) async {
    await startHost(tester);
    final bob = await join(tester, 'Bob');
    final amy = await join(tester, 'Amy');
    await pumpUntil(tester, () => host.roomManager!.users.length == 3,
        reason: '3 members');
    await openRoom(tester, bob);

    await tester.tap(find.byTooltip('Leave Room'));
    await tester.pumpAndSettle();
    expect(find.text('launch'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    expect(bob.lastEndReason, isNull);
    await pumpUntil(tester, () => host.roomManager!.users.length == 2,
        reason: 'host drops Bob');
    expect(amy.roomManager!.hasConnection, isTrue);
    expect(amy.lastEndReason, isNull);
    await cleanUp(tester);
  });
}
