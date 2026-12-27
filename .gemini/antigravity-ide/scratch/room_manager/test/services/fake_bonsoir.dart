// In-memory Bonsoir platform for tests: replaces the method/event channels so
// discovery and broadcast can be driven and inspected without a network.

import 'dart:async';

import 'package:bonsoir/bonsoir.dart';
import 'package:flutter/foundation.dart';

class FakeBonsoirPlatform extends BonsoirPlatformInterface {
  final List<FakeDiscoveryAction> discoveries = [];
  final List<FakeBroadcastAction> broadcasts = [];

  /// When true, newly created actions throw from initialize().
  bool failInitialize = false;

  /// When set, resolveService() answers found services with this host.
  String? resolveHost = '10.0.0.7';

  /// How long the platform takes to confirm that an action has started. As on
  /// Android, a stop before that has no effect.
  Duration? confirmDelay;

  FakeDiscoveryAction get lastDiscovery => discoveries.last;
  FakeBroadcastAction get lastBroadcast => broadcasts.last;

  /// Installs a fresh fake as the Bonsoir platform and returns it.
  static FakeBonsoirPlatform install() {
    final fake = FakeBonsoirPlatform();
    BonsoirPlatformInterface.instance = fake;
    return fake;
  }

  @override
  BonsoirAction<BonsoirBroadcastEvent> createBroadcastAction(
    BonsoirService service, {
    bool printLogs = kDebugMode,
  }) {
    final a = FakeBroadcastAction(service, this, failInitialize);
    broadcasts.add(a);
    return a;
  }

  @override
  BonsoirAction<BonsoirDiscoveryEvent> createDiscoveryAction(
    String type, {
    bool printLogs = kDebugMode,
  }) {
    final a = FakeDiscoveryAction(type, this, failInitialize);
    discoveries.add(a);
    return a;
  }
}

class FakeDiscoveryAction extends BonsoirAction<BonsoirDiscoveryEvent>
    with ServiceResolver {
  FakeDiscoveryAction(this.type, this._platform, this._fail);

  final String type;
  final FakeBonsoirPlatform _platform;
  final bool _fail;
  final _events = StreamController<BonsoirDiscoveryEvent>.broadcast();
  bool _initialized = false;
  bool _confirmed = false;
  bool started = false;
  bool stopped = false;
  final List<BonsoirService> resolveRequests = [];

  @override
  Stream<BonsoirDiscoveryEvent>? get eventStream =>
      _initialized ? _events.stream : null;

  @override
  Future<void> initialize() async {
    if (_fail) throw StateError('initialize failed');
    _initialized = true;
  }

  @override
  bool get isReady => _initialized && !stopped;

  @override
  bool get isStopped => stopped;

  @override
  Future<void> start() async {
    started = true;
    void confirm() {
      _confirmed = true;
      _events.add(const BonsoirDiscoveryStartedEvent());
    }

    final delay = _platform.confirmDelay;
    delay == null ? confirm() : Timer(delay, confirm);
  }

  @override
  Future<void> stop() async {
    if (_confirmed) stopped = true;
  }

  void emit(BonsoirDiscoveryEvent e) => _events.add(e);

  @override
  Future<void> resolveService(BonsoirService service) async {
    resolveRequests.add(service);
    final host = _platform.resolveHost;
    if (host == null) {
      emit(const BonsoirDiscoveryServiceResolveFailedEvent());
    } else {
      emit(BonsoirDiscoveryServiceResolvedEvent(
          service: service.copyWith(host: host)));
    }
  }
}

class FakeBroadcastAction extends BonsoirAction<BonsoirBroadcastEvent> {
  FakeBroadcastAction(this.service, this._platform, this._fail);

  final BonsoirService service;
  final FakeBonsoirPlatform _platform;
  final bool _fail;
  final _events = StreamController<BonsoirBroadcastEvent>.broadcast();
  bool _confirmed = false;
  bool initialized = false;
  bool started = false;
  bool stopped = false;

  @override
  Stream<BonsoirBroadcastEvent>? get eventStream =>
      initialized ? _events.stream : null;

  @override
  Future<void> initialize() async {
    if (_fail) throw StateError('initialize failed');
    initialized = true;
  }

  @override
  bool get isReady => initialized && !stopped;

  @override
  bool get isStopped => stopped;

  @override
  Future<void> start() async {
    started = true;
    void confirm() {
      _confirmed = true;
      _events.add(BonsoirBroadcastStartedEvent(service: service));
    }

    final delay = _platform.confirmDelay;
    delay == null ? confirm() : Timer(delay, confirm);
  }

  @override
  Future<void> stop() async {
    if (_confirmed) stopped = true;
  }
}

/// A service as the platform reports it (host is null until resolved).
BonsoirService roomService(
  String name, {
  String code = 'ABC123',
  int members = 1,
  int port = 42069,
  String? host,
}) =>
    BonsoirService.ignoreNorms(
      name: name,
      type: '_roommanager._tcp',
      port: port,
      host: host,
      attributes: {'room_code': code, 'member_count': '$members'},
    );
