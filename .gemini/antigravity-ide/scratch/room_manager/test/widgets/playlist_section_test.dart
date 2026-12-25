// The playlist on the room screen, driven by a real host (loopback sockets).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:room_manager/screens/room_screen.dart';
import 'package:room_manager/services/room_service.dart';
import 'package:room_manager/theme.dart';
import 'package:room_manager/widgets/room_state_provider.dart';

import '../services/fake_bonsoir.dart';
import '../screens/screen_test_utils.dart';

void main() {
  late RoomService host;

  setUpAll(() async {
    await (FontLoader('Figtree')
          ..addFont(rootBundle.load('assets/fonts/Figtree.ttf')))
        .load();
  });

  /// Opens the room screen of a host who shared [songs].
  Future<void> open(WidgetTester tester, List<String> songs,
      {Size size = const Size(360, 1400), double textScale = 1}) async {
    FakeBonsoirPlatform.install();
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    host = testRoomService();
    await tester.runAsync(() async {
      final dir = Directory.systemTemp.createTempSync('playlist_ui_');
      addTearDown(() => dir.deleteSync(recursive: true));
      host.fileTransferService.customStoragePath = '${dir.path}/store';
      final code = host.createRoom(roomName: 'Jazz');
      await host.initHostRoomManager(
          port: await freeTcpPort(),
          userId: 'h',
          userName: 'Host',
          roomCode: code);
      host.setCurrentRoom(code);
      for (final s in songs) {
        final f = File('${dir.path}/$s.mp3')..writeAsStringSync(s);
        await host.shareFile(f);
      }
    });
    await tester.pumpWidget(RoomStateProvider(
      service: host,
      child: MaterialApp(
          theme: buildAppTheme(Brightness.light), home: const RoomScreen()),
    ));
    await tester.pump();
  }

  Future<void> close(WidgetTester tester) async {
    await unmountApp(tester);
    await tester.runAsync(() => host.endRoom());
    await tester.pump();
  }

  List<String> order() =>
      [for (final m in host.playlist!.items) m.fileName.split('.').first];

  String? current() => host.playbackHub!.state.fileName;

  testWidgets('tap plays, next skips, the current song is marked',
      (tester) async {
    await open(tester, ['A', 'B', 'C']);
    expect(find.text('Play A'), findsOneWidget);
    await tester.tap(find.text('B'));
    await tester.pump();
    expect(current(), 'B.mp3');
    expect(find.byIcon(Icons.graphic_eq_rounded), findsOneWidget);

    await tester.tap(find.byTooltip('Next song'));
    await tester.pump();
    expect(current(), 'C.mp3');
    final next = tester.widget<IconButton>(find.byKey(const Key('player_next')));
    expect(next.onPressed, isNull, reason: 'nothing after the last song');

    await tester.tap(find.byTooltip('Previous song'));
    await tester.pump();
    expect(current(), 'B.mp3');
    await close(tester);
  });

  testWidgets('drag, play next and remove', (tester) async {
    await open(tester, ['A', 'B', 'C']);
    final handles = find.byIcon(Icons.drag_handle_rounded);
    final drag = await tester.startGesture(tester.getCenter(handles.first));
    await tester.pump(const Duration(milliseconds: 50));
    for (var i = 0; i < 6; i++) {
      await drag.moveBy(const Offset(0, 25));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await drag.up();
    await tester.pumpAndSettle();
    expect(order(), ['B', 'C', 'A']);

    await tester.tap(find.byTooltip('Options for A'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Play next'));
    await tester.pumpAndSettle();
    expect(order(), ['A', 'B', 'C']);

    await tester.tap(find.byTooltip('Options for B'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove from playlist'));
    await tester.pumpAndSettle();
    expect(order(), ['A', 'C']);
    expect(find.text('B'), findsNothing);
    await close(tester);
  });

  for (final (size, scale) in const [
    (Size(320, 568), 1.0),
    (Size(320, 568), 2.0),
    (Size(1280, 800), 1.0),
  ]) {
    testWidgets('fits $size at text scale $scale', (tester) async {
      await open(
          tester, ['A song with a very long name that never seems to end', 'B'],
          size: size, textScale: scale);
      host.playlist!.play(host.playlist!.items.first.sha256Hash);
      await tester.pump();
      expect(tester.takeException(), isNull);
      await tester.scrollUntilVisible(find.text('Members'), 100,
          scrollable: find.byType(Scrollable).first);
      expect(tester.takeException(), isNull);
      await close(tester);
    });
  }
}
