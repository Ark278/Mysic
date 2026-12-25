import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:room_manager/models/room.dart';
import 'package:room_manager/screens/create_room_screen.dart';
import 'package:room_manager/screens/file_picker_screen.dart';
import 'package:room_manager/screens/home_screen.dart';
import 'package:room_manager/screens/room_screen.dart';
import 'package:room_manager/theme.dart';
import 'package:room_manager/widgets/room_state_provider.dart';

import '../services/fake_bonsoir.dart';
import 'screen_test_utils.dart';

/// Lays out the real screens with the real font. Any overflow fails the test.
void main() {
  setUpAll(() async {
    await (FontLoader('Figtree')..addFont(rootBundle.load('assets/fonts/Figtree.ttf')))
        .load();
  });

  final screens = <String, Widget>{
    'home': const HomeScreen(),
    'create': const CreateRoomScreen(),
    'share': const FilePickerScreen(),
    'room': const RoomScreen(),
  };
  const sizes = {
    'small phone': Size(320, 568),
    'phone': Size(360, 800),
    'landscape phone': Size(800, 360),
    'tablet': Size(1280, 800),
  };

  for (final MapEntry(key: name, value: screen) in screens.entries) {
    for (final MapEntry(key: sizeName, value: size) in sizes.entries) {
      for (final scale in [1.0, 2.0]) {
        testWidgets('$name fits a $sizeName at text scale $scale', (tester) async {
          FakeBonsoirPlatform.install();
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(tester.view.reset);
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

          final service = testRoomService();
          if (name == 'room') {
            const code = 'ABC123';
            service.registerRoom(const Room(code: code, members: ['You']));
            service.joinRoom(code);
            service.setRoomName('A room with a rather long name');
          }
          await tester.pumpWidget(RoomStateProvider(
            service: service,
            child: MaterialApp(
                theme: buildAppTheme(Brightness.light), home: screen),
          ));
          await tester.pump();
          expect(tester.takeException(), isNull);
          await unmountApp(tester);
        });
      }
    }
  }
}
