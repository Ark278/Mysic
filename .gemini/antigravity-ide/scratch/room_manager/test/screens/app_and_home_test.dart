import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:room_manager/main.dart';
import 'package:room_manager/screens/create_room_screen.dart';
import 'package:room_manager/screens/home_screen.dart';
import 'package:room_manager/screens/join_room_screen.dart';
import 'package:room_manager/screens/room_screen.dart';
import 'package:room_manager/services/room_service.dart';
import 'package:room_manager/widgets/room_state_provider.dart';

import '../services/fake_bonsoir.dart';
import 'screen_test_utils.dart';

void main() {
  late RoomService service;

  setUp(() {
    FakeBonsoirPlatform.install();
    service = testRoomService();
  });

  Future<void> pumpHome(WidgetTester tester) async {
    prepareScreenTest(tester);
    await tester.pumpWidget(testApp(service, const HomeScreen()));
  }

  testWidgets('RoomManagerApp starts on the home screen (light and dark)',
      (tester) async {
    prepareScreenTest(tester);
    for (final brightness in Brightness.values) {
      tester.platformDispatcher.platformBrightnessTestValue = brightness;
      await tester.pumpWidget(
          RoomStateProvider(service: service, child: const RoomManagerApp()));
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(find.text('Room Manager'), findsOneWidget);
      final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(app.debugShowCheckedModeBanner, isFalse);
      expect(app.themeMode, ThemeMode.system);
    }
    tester.platformDispatcher.clearPlatformBrightnessTestValue();
  });

  testWidgets('home shows create / join actions and the save folder hint',
      (tester) async {
    await pumpHome(tester);
    expect(find.text('Create Room'), findsOneWidget);
    expect(find.text('Join Room'), findsOneWidget);
    expect(find.text('Tap to set save folder'), findsOneWidget);
    expect(find.text('Server is running'), findsNothing);
    expect(find.text('Rejoin Room'), findsNothing);
  });

  testWidgets('home shows the chosen save folder and follows changes',
      (tester) async {
    await pumpHome(tester);
    service.fileTransferService.customStoragePath = '/tmp/music';
    await tester.pump();
    expect(find.text('Saves to: /tmp/music'), findsOneWidget);
  });

  testWidgets('Create Room opens the create screen with a fresh code',
      (tester) async {
    await pumpHome(tester);
    await tester.tap(find.text('Create Room'));
    await tester.pumpAndSettle();
    expect(find.byType(CreateRoomScreen), findsOneWidget);
    expect(service.hostedRoomCode, matches(RegExp(r'^[A-Z0-9]{6}$')));
    expect(find.text(service.hostedRoomCode!), findsOneWidget);
  });

  testWidgets('Join Room opens the join screen and starts scanning',
      (tester) async {
    await pumpHome(tester);
    await tester.tap(find.text('Join Room'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(JoinRoomScreen), findsOneWidget);
    expect(find.text('Scanning for nearby rooms...'), findsOneWidget);
    // Let the scan timeout elapse so no timer is left pending.
    await tester.pump(const Duration(seconds: 9));
    expect(find.text('No rooms found'), findsOneWidget);
  });

  testWidgets('a still-running server offers Rejoin, which reopens the room',
      (tester) async {
    final port = (await tester.runAsync(freeTcpPort))!;
    late String code;
    await tester.runAsync(() async {
      code = service.createRoom(roomName: 'Jazz');
      await service.initHostRoomManager(
          port: port, userId: 'host1', userName: 'Host', roomCode: code);
      service.setCurrentRoom(code);
    });

    await pumpHome(tester);
    expect(find.text('Server is running'), findsOneWidget);
    await tester.tap(find.text('Rejoin Room'));
    await pumpUntil(tester, () => find.byType(RoomScreen).evaluate().isNotEmpty,
        reason: 'room screen');
    await tester.pumpAndSettle();
    expect(find.text(code), findsOneWidget);
    expect(service.isHost, isTrue);

    await unmountApp(tester);
    await tester.runAsync(service.endRoom);
  });
}
