import 'dart:async';
import 'package:bonsoir/bonsoir.dart';
import '../models/discovered_room.dart';

class DiscoveryService {
  BonsoirDiscovery? _discovery;
  final StreamController<List<DiscoveredRoom>> _controller =
      StreamController<List<DiscoveredRoom>>.broadcast();
  final List<DiscoveredRoom> _rooms = [];

  static const String serviceType = '_roommanager._tcp';

  Stream<List<DiscoveredRoom>> get roomsStream => _controller.stream;

  Future<void> start() async {
    await stop();

    try {
      _discovery = BonsoirDiscovery(type: serviceType);
      await _discovery!.initialize();
      _discovery!.eventStream!.listen(_onDiscoveryEvent);
      _discovery!.start();
    } catch (e) {
      _controller.addError(e);
    }
  }

  void _onDiscoveryEvent(BonsoirDiscoveryEvent event) {
    try {
      switch (event) {
        case BonsoirDiscoveryServiceFoundEvent():
          event.service.resolve(_discovery?.serviceResolver ?? _NoOpResolver());
        case BonsoirDiscoveryServiceResolvedEvent():
          _addOrUpdateRoom(event.service);
        case BonsoirDiscoveryServiceResolveFailedEvent():
          break;
        case BonsoirDiscoveryServiceLostEvent():
          _removeRoom(event.service);
        case BonsoirDiscoveryServiceUpdatedEvent():
          _removeRoom(event.service);
          _addOrUpdateRoom(event.service);
        default:
          break;
      }
    } catch (e) {
      _controller.addError(e);
    }
  }

  void _addOrUpdateRoom(BonsoirService service) {
    final host = service.host ?? 'Unknown';
    _rooms.removeWhere((r) => r.name == service.name && r.hostIp == host);
    _rooms.add(DiscoveredRoom(
      name: service.name,
      hostIp: host,
      port: service.port,
      roomCode: service.attributes['room_code'] ?? '',
      memberCount: int.tryParse(service.attributes['member_count'] ?? '0') ?? 0,
    ));
    _controller.add(List.unmodifiable(_rooms));
  }

  void _removeRoom(BonsoirService service) {
    // Lost events may arrive unresolved (no host): then match by name only.
    final host = service.host;
    _rooms.removeWhere((r) =>
        r.name == service.name && (host == null || r.hostIp == host));
    _controller.add(List.unmodifiable(_rooms));
  }

  Future<void> stop() async {
    try {
      await _discovery?.stop();
    } catch (_) {}
    _discovery = null;
    _rooms.clear();
  }

  void dispose() {
    stop();
    _controller.close();
  }
}

class _NoOpResolver with ServiceResolver {
  @override
  Future<void> resolveService(BonsoirService service) async {}
}
