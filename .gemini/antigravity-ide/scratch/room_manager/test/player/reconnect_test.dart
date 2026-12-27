// A client whose connection to the host breaks, over a real TCP relay that
// the test can cut.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'player_test_utils.dart';

/// Forwards connections to [target] until [cut].
class Relay {
  Relay._(this._server, this.target) {
    _server.listen((client) async {
      final Socket host;
      try {
        host = await Socket.connect('127.0.0.1', target);
      } on SocketException {
        client.destroy();
        return;
      }
      _sockets.addAll([client, host]);
      void join(Socket from, Socket to) => from.listen(to.add,
          onDone: to.destroy, onError: (_) => to.destroy());
      join(client, host);
      join(host, client);
      for (final s in [client, host]) {
        s.done.catchError((_) {});
      }
    });
  }

  static Future<Relay> start(int target) async =>
      Relay._(await ServerSocket.bind('127.0.0.1', 0), target);

  final ServerSocket _server;
  final int target;
  final List<Socket> _sockets = [];

  int get port => _server.port;

  void cut() {
    for (final s in _sockets) {
      s.destroy();
    }
    _sockets.clear();
  }

  Future<void> close() async {
    cut();
    await _server.close();
  }
}

void main() {
  late PlayerHarness h;
  late Relay relay;
  late PDevice host, a;

  setUp(() async {
    h = PlayerHarness();
    await h.setUp();
    host = await h.host();
    relay = await Relay.start(h.port);
    a = await h.client('a',
        via: relay.port, reconnectWindow: const Duration(seconds: 3));
    await h.waitMembers(host, 2);
    await h.synced([host, a]);
  });

  tearDown(() async {
    await h.tearDown();
    await relay.close();
  });

  test('a dropped client gets back in, is ready again and hears what comes '
      'next', () async {
    host.svc.load(h.trackHash, fileName: 'track.mp3');
    await waitUntil(() => host.hub!.state.ready['u_a'] == true,
        reason: 'a ready');

    relay.cut();
    await waitUntil(() => a.rm.isReconnecting, reason: 'a notices');
    expect(a.rm.hasConnection, isTrue);
    await waitUntil(
        () => !a.rm.isReconnecting && host.hub!.state.ready['u_a'] == true,
        reason: 'a back and ready');
    expect(host.rm.users.map((u) => u.id), ['u_host', 'u_a']);

    host.svc.play();
    await waitUntil(() => a.backend.playing, reason: 'a plays');
  });

  test('the client gives up when the host does not come back', () async {
    await relay.close();
    await waitUntil(() => a.rm.isReconnecting, reason: 'a notices');
    await waitUntil(() => !a.rm.hasConnection, reason: 'a gives up');
    expect(a.rm.users, isEmpty);
    expect(a.rm.leftLocally, isFalse);
  });

  test('the host ending the room is final', () async {
    await host.rm.endRoom();
    await waitUntil(() => !a.rm.hasConnection, reason: 'a out');
    expect(a.rm.isReconnecting, isFalse);
    expect(a.rm.roomEndedReason, 'host_left');
  });

  test('leaving while reconnecting stops the attempts', () async {
    relay.cut();
    await waitUntil(() => a.rm.isReconnecting, reason: 'a notices');
    a.rm.leaveRoom();
    expect(a.rm.hasConnection, isFalse);
    await sleepMs(800);
    expect(a.rm.hasConnection, isFalse);
    await h.waitMembers(host, 1);
  });
}
