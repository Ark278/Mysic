// Network discovery (NSD / mDNS) for package:bonsoir.
import 'dart:async';
import 'dart:js_interop';

import 'package:bonsoir_platform_interface/bonsoir_platform_interface.dart';
import 'package:virtual_lan/src/lan.dart';

void register() => BonsoirPlatformInterface.instance = _Bonsoir();

class _Bonsoir extends BonsoirPlatformInterface {
  @override
  BonsoirAction<BonsoirBroadcastEvent> createBroadcastAction(BonsoirService service, {bool printLogs = false}) =>
      _Broadcast(service);

  @override
  BonsoirAction<BonsoirDiscoveryEvent> createDiscoveryAction(String type, {bool printLogs = false}) => _Discovery(type);
}

abstract class _Action<T extends BonsoirEvent> extends BonsoirAction<T> {
  StreamController<T>? events;
  bool _stopped = false;

  @override
  Stream<T>? get eventStream => events?.stream;
  @override
  bool get isReady => events != null && !_stopped;
  @override
  bool get isStopped => _stopped;

  @override
  Future<void> initialize() async => events ??= StreamController.broadcast();

  void emit(T event) {
    if (!_stopped) events!.add(event);
  }

  void hangUp();

  T stoppedEvent();

  @override
  Future<void> stop() async {
    if (_stopped) return;
    if (events != null) emit(stoppedEvent());
    _stopped = true;
    hangUp();
  }
}

class _Broadcast extends _Action<BonsoirBroadcastEvent> {
  _Broadcast(this.service);

  final BonsoirService service;
  LanPublication? _live;

  @override
  Future<void> start() async {
    final live = await vlan.publish({
      'name': service.name,
      'type': service.type,
      'port': service.port,
      'attributes': service.attributes,
    }.jsify() as JSObject).toDart;
    if (_stopped) return live.stop();
    _live = live;
    final actual = service.copyWith(name: live.name);
    if (live.name != service.name) emit(BonsoirBroadcastNameAlreadyExistsEvent(service: actual));
    emit(BonsoirBroadcastStartedEvent(service: actual));
  }

  @override
  BonsoirBroadcastEvent stoppedEvent() => BonsoirBroadcastStoppedEvent(service: service);

  @override
  void hangUp() => _live?.stop();
}

class _Discovery extends _Action<BonsoirDiscoveryEvent> with ServiceResolver {
  _Discovery(this.type);

  final String type;
  final Map<String, BonsoirService> _found = {};
  LanBrowse? _live;

  static BonsoirService _service(Object? js) {
    final m = js as Map;
    return BonsoirService.ignoreNorms(
      name: m['name'] as String,
      type: m['type'] as String,
      host: m['host'] as String?,
      port: (m['port'] as num).toInt(),
      attributes: Map<String, String>.from(m['attributes'] as Map),
    );
  }

  @override
  Future<void> start() async {
    emit(const BonsoirDiscoveryStartedEvent());
    final live = await vlan.browse(type, _onEvent.toJS).toDart;
    if (_stopped) return live.stop();
    _live = live;
  }

  void _onEvent(String event, JSObject raw) {
    final service = _service(raw.dartify());
    if (event == 'found') {
      // Android first reports a bare name. Port and attributes come with the
      // resolve, or with a later update if the app does not resolve.
      final bare = service.copyWith(port: 0, attributes: const {});
      _found[service.name] = bare;
      emit(BonsoirDiscoveryServiceFoundEvent(service: bare));
      Timer(const Duration(milliseconds: 400), () {
        if (!identical(_found[service.name], bare)) return;
        final named = _found[service.name] = bare.copyWith(attributes: service.attributes);
        emit(BonsoirDiscoveryServiceUpdatedEvent(service: named));
      });
    } else {
      emit(BonsoirDiscoveryServiceLostEvent(service: _found.remove(service.name) ?? service));
    }
  }

  @override
  Future<void> resolveService(BonsoirService service) async {
    try {
      final resolved = _service((await vlan.resolve(service.name, service.type).toDart).dartify());
      if (_found.containsKey(resolved.name)) _found[resolved.name] = resolved;
      emit(BonsoirDiscoveryServiceResolvedEvent(service: resolved));
      emit(BonsoirDiscoveryServiceUpdatedEvent(service: resolved)); // recent Android versions follow up
    } catch (_) {
      emit(const BonsoirDiscoveryServiceResolveFailedEvent());
    }
  }

  @override
  void hangUp() => _live?.stop();

  @override
  BonsoirDiscoveryEvent stoppedEvent() => const BonsoirDiscoveryStoppedEvent();
}
