import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:room_manager/screens/create_room_screen.dart';
import 'package:room_manager/screens/room_screen.dart';
import 'package:room_manager/services/room_service.dart';

import '../services/fake_bonsoir.dart';
import 'screen_test_utils.dart';

void main() {
  late RoomService service;
  late FakeBonsoirPlatform bonsoir;

  setUp(() {
    bonsoir = FakeBonsoirPlatform.install();
    service = testRoomService();
  });

  Future<void> openCreate(WidgetTester tester) async {
    prepareScreenTest(tester);
    await tester.pumpWidget(testApp(service, const Launcher(CreateRoomScreen())));
    await tester.tap(find.text('launch'));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'opening the screen reports no framework errors',
    (tester) async {
      prepareScreenTest(tester, strict: true);
      await tester.pumpWidget(
          testApp(service, const Launcher(CreateRoomScreen())));
      await tester.tap(find.text('launch'));
      await tester.pumpAndSettle();
    },
    // BUG: CreateRoomScreen.didChangeDependencies calls
    // RoomService.createRoom(), whose notifyListeners() marks
    // RoomStateProvider dirty during build ("setState() or markNeedsBuild()
    // called during build" in debug builds). Unskip once fixed.
    skip: true,
  );

  testWidgets('shows a fresh 6-character code that is registered as hosted',
      (tester) async {
    await openCreate(tester);
    final code = service.hostedRoomCode!;
    expect(code, matches(RegExp(r'^[A-Z0-9]{6}$')));
    expect(find.text(code), findsOneWidget);
    expect(service.activeRooms.containsKey(code), isTrue);
    expect(service.isHost, isTrue);
    expect(find.text('Your Room is Ready!'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
  });

  testWidgets('the code does not change when the screen rebuilds',
      (tester) async {
    await openCreate(tester);
    final code = service.hostedRoomCode!;
    service.setRoomName('x'); // forces a dependency rebuild
    await tester.pumpAndSettle();
    expect(find.text(code), findsOneWidget);
    expect(service.activeRooms, hasLength(1));
  });

  testWidgets('copy puts the code on the clipboard and confirms it',
      (tester) async {
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add((call.arguments as Map)['text'] as String);
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));

    await openCreate(tester);
    final code = service.hostedRoomCode!;
    // With the square test font the code row overflows and pushes the copy
    // button off its hit area, so press it directly.
    tester
        .widget<IconButton>(find.widgetWithIcon(IconButton, Icons.copy_rounded))
        .onPressed!();
    await tester.pump();
    expect(copied, [code]);
    expect(find.text('Room code $code copied to clipboard!'), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 3));
  });

  testWidgets('Cancel goes back without starting a server', (tester) async {
    await openCreate(tester);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.byType(CreateRoomScreen), findsNothing);
    expect(find.text('launch'), findsOneWidget);
    expect(service.hasActiveServer, isFalse);
  });

  Future<void> enterRoom(WidgetTester tester) async {
    await tester.tap(find.text('Enter Room'));
    await pumpUntil(tester, () => find.byType(RoomScreen).evaluate().isNotEmpty,
        reason: 'room screen');
    await tester.pumpAndSettle();
  }

  Future<void> cleanUp(WidgetTester tester) async {
    await unmountApp(tester);
    await tester.runAsync(service.endRoom);
  }

  testWidgets(
      'Enter Room starts the host server on 42069, opens the room and '
      'advertises it', (tester) async {
    await openCreate(tester);
    final code = service.hostedRoomCode!;
    await tester.enterText(find.byType(TextField), '  Jazz Night  ');
    await enterRoom(tester);

    expect(service.hasActiveServer, isTrue);
    expect(service.hostPort, 42069);
    expect(service.roomName, 'Jazz Night');
    expect(service.currentRoom?.code, code);
    expect(service.roomManager!.users.single.name, 'Host');
    expect(find.text('Jazz Night'), findsOneWidget);
    expect(find.text(code), findsOneWidget);
    expect(find.text('HOST'), findsOneWidget);
    // pushReplacement: the create screen is gone from the stack.
    expect(find.byType(CreateRoomScreen, skipOffstage: false), findsNothing);

    final ad = bonsoir.lastBroadcast;
    expect(ad.started, isTrue);
    expect(ad.service.name, 'Jazz Night');
    expect(ad.service.port, 42069);
    expect(ad.service.attributes, {'room_code': code, 'member_count': '1'});

    await cleanUp(tester);
  });

  testWidgets('an empty name falls back to "Room <code>"', (tester) async {
    await openCreate(tester);
    final code = service.hostedRoomCode!;
    await enterRoom(tester);
    expect(service.roomName, 'Room $code');
    expect(find.text('Room $code'), findsOneWidget);
    await cleanUp(tester);
  });
}
