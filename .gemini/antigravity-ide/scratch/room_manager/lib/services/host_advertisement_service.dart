import 'package:bonsoir/bonsoir.dart';

class HostAdvertisementService {
  BonsoirBroadcast? _broadcast;
  BonsoirService? _service;

  static const String serviceType = '_roommanager._tcp';
  static const int defaultPort = 42069;

  Future<void> start({
    required String name,
    required String roomCode,
    int port = defaultPort,
    int memberCount = 1,
  }) async {
    await stop();

    try {
      _service = BonsoirService.ignoreNorms(
        name: name,
        type: serviceType,
        port: port,
        attributes: {
          'room_code': roomCode,
          'member_count': memberCount.toString(),
        },
      );

      _broadcast = BonsoirBroadcast(service: _service!);
      await _broadcast!.initialize();
      await _broadcast!.start();
    } catch (_) {
      _broadcast = null;
      _service = null;
    }
  }

  Future<void> updateMemberCount(int count) async {
    if (_service == null) return;

    final oldName = _service!.name;
    final oldPort = _service!.port;
    final oldRoomCode = _service!.attributes['room_code'] ?? '';

    await stop();

    try {
      _service = BonsoirService.ignoreNorms(
        name: oldName,
        type: serviceType,
        port: oldPort,
        attributes: {
          'room_code': oldRoomCode,
          'member_count': count.toString(),
        },
      );

      _broadcast = BonsoirBroadcast(service: _service!);
      await _broadcast!.initialize();
      await _broadcast!.start();
    } catch (_) {
      _broadcast = null;
      _service = null;
    }
  }

  Future<void> stop() async {
    try {
      await _broadcast?.stop();
    } catch (_) {}
    _broadcast = null;
    _service = null;
  }
}
