import 'dart:async';

import 'package:bonsoir/bonsoir.dart';
import 'package:flutter/foundation.dart';

/// Announces the hosted room on the local network over mDNS.
///
/// The announcement is made once per room and not repeated when members come
/// and go: withdrawing and re-announcing it makes the room vanish from other
/// phones for a while. Phones that search read the current member count from
/// the host itself (see `RoomManager.infoPath`).
///
/// Calls run one after another, in order. Android ignores a stop that comes
/// before the registration has finished, which would leave the old room
/// announced until the app is killed.
class HostAdvertisementService {
  static const String serviceType = '_roommanager._tcp';
  static const int defaultPort = 42069;

  /// How long to wait for the platform to confirm a registration.
  static const Duration registrationTimeout = Duration(seconds: 3);

  BonsoirBroadcast? _broadcast;
  StreamSubscription<BonsoirBroadcastEvent>? _events;
  Completer<void>? _registered;
  Future<void>? _queue;

  Future<void> start({
    required String name,
    required String roomCode,
    int port = defaultPort,
    int memberCount = 1,
  }) =>
      _enqueue(() async {
        await _stop();
        final broadcast = BonsoirBroadcast(
          service: BonsoirService.ignoreNorms(
            name: name,
            type: serviceType,
            port: port,
            attributes: {
              'room_code': roomCode,
              'member_count': memberCount.toString(),
            },
          ),
        );
        await broadcast.initialize();
        final registered = Completer<void>();
        void settle() {
          if (!registered.isCompleted) registered.complete();
        }

        _events = broadcast.eventStream?.listen((event) {
          if (event is BonsoirBroadcastStartedEvent) settle();
        }, onError: (Object e) {
          debugPrint('[ADVERTISE] Registration failed: $e');
          settle();
        });
        _registered = registered;
        _broadcast = broadcast;
        await broadcast.start();
      });

  Future<void> stop() => _enqueue(_stop);

  Future<void> _enqueue(Future<void> Function() action) =>
      _queue = (_queue ?? Future<void>.value()).then((_) => action()).catchError((Object e) {
        debugPrint('[ADVERTISE] Failed: $e');
      });

  Future<void> _stop() async {
    final broadcast = _broadcast;
    if (broadcast == null) return;
    _broadcast = null;
    try {
      await _registered?.future.timeout(registrationTimeout, onTimeout: () {});
      await broadcast.stop();
    } finally {
      unawaited(_events?.cancel());
      _events = null;
      _registered = null;
    }
  }
}
