import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:room_manager/player/playback_service.dart';
import 'package:room_manager/player/playback_state.dart';
import 'package:room_manager/services/file_transfer_service.dart';
import 'package:room_manager/sync/offset_store.dart';
import 'package:room_manager/widgets/player_panel.dart';

import '../player/player_test_utils.dart' show MemoryPersistence;

/// Minimal stand-in for [PlaybackService]: only what the panel reads, plus a
/// log of controller calls.
class FakePlayback extends ChangeNotifier implements PlaybackService {
  FakePlayback({this.canControl = true, OffsetStore? store}) : _store = store;

  @override
  bool canControl;
  PlaybackState _state = PlaybackState.idle;
  OffsetStore? _store;
  int position = 0;
  final List<String> calls = [];
  bool disposed = false;

  @override
  PlaybackState get state => _state;
  set state(PlaybackState s) {
    _state = s;
    notifyListeners();
  }

  @override
  OffsetStore? get offsetStore => _store;
  @override
  void attachOffsetStore(OffsetStore store) => _store = store;
  @override
  int get userOffsetMs => _store?.offsetMs ?? 0;
  @override
  int get positionMs => position;
  @override
  int? get durationMs => _state.durationMs;
  @override
  bool get isReady => true;
  @override
  double get syncedOffsetMs => 12.5;
  @override
  int? get rttMs => 4;
  @override
  double? get lastDriftErrorMs => -1.5;
  @override
  double get playStartCostMs => 30;

  @override
  void load(String trackHash, {String? fileName, int? durationMs}) =>
      calls.add('load $trackHash $fileName');
  @override
  void play([int? positionMs]) => calls.add('play $positionMs');
  @override
  void pause() => calls.add('pause');
  @override
  void seek(int positionMs) => calls.add('seek $positionMs');

  @override
  void dispose() {
    disposed = true;
    super.dispose();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _loaded = PlaybackState(
  trackHash: 'abc',
  fileName: 'song.mp3',
  durationMs: 180000,
  status: PlaybackStatus.paused,
  pausedAtMs: 65000,
  ready: {'u1': true, 'u2': true, 'u3': false},
);

Widget _host(Widget child) => MaterialApp(
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

OffsetStore _memStore() => OffsetStore(persistence: MemoryPersistence());

Slider _slider(WidgetTester t) =>
    t.widget<Slider>(find.byKey(const Key('player_seek')));

void main() {
  test('formatPlaybackTime', () {
    expect(formatPlaybackTime(0), '0:00');
    expect(formatPlaybackTime(65000), '1:05');
    expect(formatPlaybackTime(-5), '0:00');
    expect(formatPlaybackTime(600999), '10:00');
  });

  testWidgets('no track loaded: says so and shows no controls', (tester) async {
    final p = FakePlayback(store: _memStore());
    await tester.pumpWidget(_host(PlayerPanel(playback: p)));

    expect(find.text('Nothing playing'), findsOneWidget);
    expect(find.byKey(const Key('player_ready_count')), findsNothing);
    expect(find.byKey(const Key('player_play_pause')), findsNothing);
    expect(find.byKey(const Key('player_seek')), findsNothing);
  });

  testWidgets('host: controls enabled, play/pause/seek call the service',
      (tester) async {
    final p = FakePlayback(store: _memStore())..position = 65000;
    p.state = _loaded;
    await tester.pumpWidget(_host(PlayerPanel(playback: p)));

    expect(find.text('song'), findsOneWidget);
    expect(find.text('1:05'), findsOneWidget);
    expect(find.text('3:00'), findsOneWidget);
    expect(find.byKey(const Key('player_host_hint')), findsNothing);
    expect(_slider(tester).onChanged, isNotNull);

    await tester.tap(find.byKey(const Key('player_play_pause')));
    expect(p.calls, ['play null']);

    p.state = _loaded.copyWith(status: PlaybackStatus.playing, anchorServerMs: 1);
    await tester.pump();
    expect(find.byIcon(Icons.pause_rounded), findsOneWidget);

    // The ticker refreshes the position while playing.
    p.position = 70000;
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('1:10'), findsOneWidget);

    await tester.tap(find.byKey(const Key('player_play_pause')));
    expect(p.calls.last, 'pause');

    _slider(tester).onChangeEnd!(90000);
    expect(p.calls.last, 'seek 90000');

    p.state = _loaded;
    await tester.pump();
  });

  testWidgets('non-host: controls disabled, hint and position shown',
      (tester) async {
    final p = FakePlayback(canControl: false, store: _memStore())
      ..position = 65000;
    p.state = _loaded.copyWith(status: PlaybackStatus.playing, anchorServerMs: 1);
    await tester.pumpWidget(_host(PlayerPanel(playback: p)));

    expect(find.text('Host controls playback'), findsOneWidget);
    expect(find.byKey(const Key('player_play_pause')), findsNothing);
    expect(_slider(tester).onChanged, isNull);
    expect(_slider(tester).value, 65000);

    p.position = 75000;
    await tester.pump(const Duration(milliseconds: 250));
    expect(_slider(tester).value, 75000);

    p.state = _loaded;
    await tester.pump();
  });

  testWidgets('ready count', (tester) async {
    final p = FakePlayback(store: _memStore());
    p.state = _loaded;
    await tester.pumpWidget(_host(PlayerPanel(playback: p)));
    expect(find.text('2 of 3 phones ready'), findsOneWidget);

    p.state = _loaded.copyWith(ready: {'u1': true, 'u2': true, 'u3': true});
    await tester.pump();
    expect(find.text('Ready on 3 phones'), findsOneWidget);
  });

  testWidgets('offset buttons change the offset of the loaded store',
      (tester) async {
    final p = FakePlayback();
    final store = _memStore();
    await tester.pumpWidget(_host(PlayerPanel(
      playback: p,
      loadOffsetStore: () async => store,
    )));
    await tester.pump();

    expect(p.offsetStore, same(store));
    expect(find.text('Sync offset'), findsOneWidget);
    await tester.tap(find.byKey(const Key('offset_plus')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('offset_plus')));
    await tester.pump();
    expect(store.offsetMs, 20);
    expect(p.userOffsetMs, 20);
    expect(find.text('+20 ms'), findsOneWidget);

    await tester.tap(find.byKey(const Key('offset_minus')));
    await tester.pump();
    expect(store.offsetMs, 10);
  });

  testWidgets('sync details open in a sheet', (tester) async {
    final p = FakePlayback(store: _memStore());
    await tester.pumpWidget(_host(PlayerPanel(playback: p)));
    expect(find.text('12.5 ms'), findsNothing);

    await tester.tap(find.byTooltip('Sync details'));
    await tester.pumpAndSettle();
    expect(find.text('12.5 ms'), findsOneWidget);
    expect(find.text('4 ms'), findsOneWidget);
    expect(find.text('-1.5 ms'), findsOneWidget);
    expect(find.text('30.0 ms'), findsOneWidget);
  });

  testWidgets('host: at the end of the song the button plays it again',
      (tester) async {
    final p = FakePlayback(store: _memStore())..position = 180000;
    p.state = _loaded.copyWith(status: PlaybackStatus.playing, anchorServerMs: 1);
    await tester.pumpWidget(_host(PlayerPanel(playback: p)));
    expect(find.byTooltip('Play again'), findsOneWidget);
    await tester.tap(find.byKey(const Key('player_play_pause')));
    expect(p.calls, ['play 0']);
    p.state = _loaded;
    await tester.pump();
  });

  testWidgets('service disposed before the panel unmounts', (tester) async {
    final p = FakePlayback(store: _memStore());
    await tester.pumpWidget(_host(PlayerPanel(playback: p)));
    p.dispose();
    await tester.pumpWidget(const SizedBox());
    expect(p.disposed, isTrue);
  });

  testWidgets('host: "Play shared file" loads and plays the last shared file',
      (tester) async {
    final files = FileTransferService();
    final dir = Directory.systemTemp.createTempSync('player_panel_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final meta = await tester.runAsync(() async {
      final f = await File('${dir.path}/track.mp3').writeAsBytes([1, 2, 3]);
      final m = await files.shareFile(
          file: f, senderUserId: 'u1', senderName: 'Host');
      await files.stopSharing();
      return m;
    });
    expect(files.lastAvailableMetadata, meta);

    final host = FakePlayback(store: _memStore());
    await tester.pumpWidget(_host(PlayerPanel(playback: host, files: files)));
    await tester.tap(find.byKey(const Key('player_play_shared')));
    expect(host.calls, ['load ${meta!.sha256Hash} track.mp3', 'play 0']);

    // Offered as a switch while something else is loaded, and not at all once
    // it is the loaded track.
    host.state = _loaded;
    await tester.pump();
    expect(find.text('Switch to track'), findsOneWidget);
    host.state = _loaded.copyWith(trackHash: meta.sha256Hash);
    await tester.pump();
    expect(find.byKey(const Key('player_play_shared')), findsNothing);

    final guest = FakePlayback(canControl: false, store: _memStore());
    await tester.pumpWidget(_host(PlayerPanel(playback: guest, files: files)));
    expect(find.byKey(const Key('player_play_shared')), findsNothing);
  });
}
