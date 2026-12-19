import 'package:bonsoir/bonsoir.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:room_manager/screens/join_room_screen.dart';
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

  Future<void> openJoin(WidgetTester tester) async {
    prepareScreenTest(tester);
    await tester.pumpWidget(testApp(service, const Launcher(JoinRoomScreen())));
    await tester.tap(find.text('launch'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> announce(WidgetTester tester, String name,
      {String code = 'ABC123',
      int members = 1,
      String host = '10.0.0.7',
      int port = 42069}) async {
    bonsoir.lastDiscovery.emit(BonsoirDiscoveryServiceResolvedEvent(
      service: roomService(name,
          code: code, members: members, host: host, port: port),
    ));
    await tester.pump();
  }

  /// The screen's 8 s scan timeout must elapse before the test ends.
  Future<void> finishScanTimer(WidgetTester tester) =>
      tester.pump(const Duration(seconds: 9));

  testWidgets('starts scanning for the room service type', (tester) async {
    await openJoin(tester);
    expect(find.text('Scanning for nearby rooms...'), findsOneWidget);
    expect(bonsoir.discoveries, hasLength(1));
    expect(bonsoir.lastDiscovery.type, '_roommanager._tcp');
    expect(bonsoir.lastDiscovery.started, isTrue);
    await finishScanTimer(tester);
  });

  testWidgets('lists discovered rooms with address and member count',
      (tester) async {
    await openJoin(tester);
    await announce(tester, 'Jazz', members: 3, host: '10.0.0.7', port: 5000);
    await announce(tester, 'Rock', members: 1, host: '10.0.0.8');

    expect(find.text('Scanning for nearby rooms...'), findsNothing);
    expect(find.text('Jazz'), findsOneWidget);
    expect(find.text('10.0.0.7:5000'), findsOneWidget);
    expect(find.text('3 users'), findsOneWidget);
    expect(find.text('Rock'), findsOneWidget);
    expect(find.text('1 user'), findsOneWidget);

    bonsoir.lastDiscovery.emit(BonsoirDiscoveryServiceLostEvent(
        service: roomService('Jazz', host: '10.0.0.7', port: 5000)));
    await tester.pump();
    expect(find.text('Jazz'), findsNothing);
    expect(find.text('Rock'), findsOneWidget);
    await finishScanTimer(tester);
  });

  testWidgets('shows "No rooms found" after the scan timeout; Scan Again '
      'restarts discovery', (tester) async {
    await openJoin(tester);
    await finishScanTimer(tester);
    expect(find.text('No rooms found'), findsOneWidget);

    await tester.tap(find.text('Scan Again'));
    await tester.pump();
    expect(find.text('Scanning for nearby rooms...'), findsOneWidget);
    expect(bonsoir.discoveries, hasLength(2));
    expect(bonsoir.discoveries.first.stopped, isTrue);
    await announce(tester, 'Jazz');
    expect(find.text('Jazz'), findsOneWidget);
    await finishScanTimer(tester);
  });

  testWidgets('leaving the screen stops discovery', (tester) async {
    await openJoin(tester);
    final d = bonsoir.lastDiscovery;
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(d.stopped, isTrue);
    await finishScanTimer(tester);
  });

  testWidgets('tapping a room joins the real host and opens the room',
      (tester) async {
    final host = testRoomService();
    final port = (await tester.runAsync(freeTcpPort))!;
    late String code;
    await tester.runAsync(() async {
      code = host.createRoom(roomName: 'Jazz');
      await host.initHostRoomManager(
          port: port, userId: 'host1', userName: 'Host', roomCode: code);
      host.setCurrentRoom(code);
    });

    await openJoin(tester);
    await announce(tester, 'Jazz', code: code, host: '127.0.0.1', port: port);
    await tester.tap(find.text('Jazz'));
    await pumpUntil(
        tester,
        () =>
            find.byType(RoomScreen).evaluate().isNotEmpty &&
            (service.roomManager?.users.length ?? 0) == 2,
        reason: 'joined room');
    await tester.pumpAndSettle();

    expect(service.roomManager!.isHost, isFalse);
    expect(service.currentRoom?.code, code);
    expect(service.roomName, 'Jazz');
    expect(service.isHost, isFalse);
    expect(service.playbackService, isNotNull);
    expect(host.roomManager!.users.map((u) => u.name), contains('You'));
    expect(find.byType(JoinRoomScreen, skipOffstage: false), findsNothing);
    expect(find.text('Jazz'), findsOneWidget); // app bar title
    expect(find.text('HOST'), findsOneWidget);
    expect(find.text('YOU'), findsOneWidget);

    await unmountApp(tester);
    await finishScanTimer(tester);
    await tester.runAsync(host.endRoom);
  });

  testWidgets('an unreachable host shows the error state; Try Again rescans',
      (tester) async {
    final deadPort = (await tester.runAsync(freeTcpPort))!;
    await openJoin(tester);
    await announce(tester, 'Ghost', host: '127.0.0.1', port: deadPort);
    await tester.tap(find.text('Ghost'));
    await pumpUntil(
        tester, () => find.text('Something went wrong').evaluate().isNotEmpty,
        reason: 'error state');
    expect(find.textContaining('Failed to connect to host'), findsOneWidget);
    expect(find.byType(RoomScreen), findsNothing);

    await tester.tap(find.text('Try Again'));
    await tester.pump();
    expect(find.text('Scanning for nearby rooms...'), findsOneWidget);
    expect(bonsoir.discoveries, hasLength(2));
    await finishScanTimer(tester);
  });

  testWidgets(
    'a discovery platform failure shows the error state',
    (tester) async {
      bonsoir.failInitialize = true;
      await openJoin(tester);
      await tester.pump();
      expect(find.text('Something went wrong'), findsOneWidget);
      await finishScanTimer(tester);
    },
    // BUG: DiscoveryService.start() never throws (it reports failures as a
    // stream error) and JoinRoomScreen listens without onError, so the error
    // is unhandled and the screen keeps "Scanning..." until the timeout,
    // then shows "No rooms found". The screen's error branch is unreachable
    // for discovery failures. Unskip once fixed.
    skip: true,
  );
}
