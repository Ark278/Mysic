import 'dart:async';
import 'package:bonsoir/bonsoir.dart';
import 'package:flutter/foundation.dart';
import '../models/discovered_room.dart';
import 'lan_scanner.dart';

/// Lists the rooms on the local network, found in two ways at once: mDNS
/// announcements, and asking the phones on the same Wi-Fi ([LanScanner]).
class DiscoveryService {
  DiscoveryService({LanScanner? scanner, this.scanInterval = const Duration(seconds: 4)})
      : _scanner = scanner ?? LanScanner();

  static const String serviceType = '_roommanager._tcp';

  /// How long to wait for the platform to confirm that a search started.
  static const Duration startTimeout = Duration(seconds: 2);

  /// A room that answered before is dropped after this many scans without it.
  static const int missedScans = 2;

  /// Pause between two scans of the network.
  final Duration scanInterval;

  final LanScanner _scanner;
  BonsoirDiscovery? _discovery;
  StreamSubscription<BonsoirDiscoveryEvent>? _events;
  Completer<void>? _started;
  Timer? _scanTimer;

  /// Changes on every start and stop, so late answers can be told apart.
  int _run = 0;

  final StreamController<List<DiscoveredRoom>> _controller =
      StreamController<List<DiscoveredRoom>>.broadcast();
  final List<DiscoveredRoom> _rooms = [];

  /// Scans missed in a row, for each room that has answered one.
  final Map<DiscoveredRoom, int> _missed = {};

  Stream<List<DiscoveredRoom>> get roomsStream => _controller.stream;

  Future<void> start() async {
    await stop();
    final run = _run;
    unawaited(_scan(run));

    try {
      final discovery = BonsoirDiscovery(type: serviceType);
      await discovery.initialize();
      if (run != _run) return;
      final started = Completer<void>();
      _started = started;
      _discovery = discovery;
      _events = discovery.eventStream!.listen((event) {
        if (event is BonsoirDiscoveryStartedEvent && !started.isCompleted) {
          started.complete();
        }
        if (run == _run) _onDiscoveryEvent(event);
      }, onError: (Object e) {
        // Scanning goes on without mDNS.
        debugPrint('[DISCOVERY] mDNS error: $e');
        if (!started.isCompleted) started.complete();
      });
      await discovery.start();
    } catch (e) {
      if (run == _run) _controller.addError(e);
    }
  }

  Future<void> _scan(int run) async {
    try {
      final found = await _scanner.scan();
      if (run != _run) return;
      _onScanned(found);
    } catch (e) {
      debugPrint('[DISCOVERY] Scan failed: $e');
    }
    if (run == _run) _scanTimer = Timer(scanInterval, () => _scan(run));
  }

  void _onScanned(List<DiscoveredRoom> found) {
    var changed = false;
    for (final room in found) {
      if (_put(room)) changed = true;
      _missed[room] = 0;
    }
    for (final room in _missed.keys.toList()) {
      if (found.contains(room)) continue;
      final missed = _missed[room]! + 1;
      if (missed < missedScans) {
        _missed[room] = missed;
      } else {
        _missed.remove(room);
        if (_rooms.remove(room)) changed = true;
      }
    }
    if (changed) _emit();
  }

  void _onDiscoveryEvent(BonsoirDiscoveryEvent event) {
    switch (event) {
      case BonsoirDiscoveryServiceFoundEvent():
        final resolver = _discovery?.serviceResolver;
        if (resolver == null) return;
        event.service.resolve(resolver).catchError((Object e) {
          debugPrint('[DISCOVERY] Could not resolve: $e');
        });
      case BonsoirDiscoveryServiceResolvedEvent():
      case BonsoirDiscoveryServiceUpdatedEvent():
        final service = event.service;
        if (service != null) _onAnnounced(service);
      case BonsoirDiscoveryServiceLostEvent():
        _removeRoom(event.service);
      default:
        break;
    }
  }

  void _onAnnounced(BonsoirService service) {
    final host = service.host;
    // Updates can arrive before the address is known, and the room server
    // only takes IPv4 connections.
    if (host == null || host.contains(':')) return;
    final room = DiscoveredRoom(
      name: service.name,
      hostIp: host,
      port: service.port,
      roomCode: service.attributes['room_code'] ?? '',
      memberCount: int.tryParse(service.attributes['member_count'] ?? '0') ?? 0,
    );
    // The host's own answer is newer than its announcement.
    if (_missed.keys.any((r) => r.hostIp == host && r.port == room.port)) {
      return;
    }
    if (_put(room)) _emit();
  }

  /// Adds [room] in place of what was known at its address. Returns whether
  /// that changed anything.
  bool _put(DiscoveredRoom room) {
    final i = _rooms
        .indexWhere((r) => r.hostIp == room.hostIp && r.port == room.port);
    if (i < 0) {
      _rooms.add(room);
      return true;
    }
    final old = _rooms[i];
    if (old == room &&
        old.roomCode == room.roomCode &&
        old.memberCount == room.memberCount) {
      return false;
    }
    if (old != room) _missed.remove(old);
    _rooms[i] = room;
    return true;
  }

  void _removeRoom(BonsoirService service) {
    // Lost events may arrive unresolved (no host): then match by name only.
    final host = service.host;
    bool lost(DiscoveredRoom r) =>
        r.name == service.name && (host == null || r.hostIp == host);
    _missed.removeWhere((r, _) => lost(r));
    _rooms.removeWhere(lost);
    _emit();
  }

  void _emit() {
    if (!_controller.isClosed) _controller.add(List.unmodifiable(_rooms));
  }

  Future<void> stop() async {
    _run++;
    _scanTimer?.cancel();
    _scanTimer = null;
    _rooms.clear();
    _missed.clear();
    final discovery = _discovery;
    final events = _events;
    final started = _started;
    _discovery = null;
    _events = null;
    _started = null;
    if (discovery == null) return;
    try {
      // Android ignores a stop that comes before the search has started, and
      // would then keep searching until the app is killed.
      await started?.future.timeout(startTimeout, onTimeout: () {});
      await discovery.stop();
    } catch (e) {
      debugPrint('[DISCOVERY] Stop failed: $e');
    }
    unawaited(events?.cancel());
  }

  void dispose() {
    stop();
    _controller.close();
  }
}
