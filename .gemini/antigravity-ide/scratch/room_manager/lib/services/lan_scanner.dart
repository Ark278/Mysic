import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/discovered_room.dart';
import 'host_advertisement_service.dart';
import 'room_manager.dart';

/// Finds rooms by asking the phones on the same Wi-Fi directly.
///
/// mDNS depends on multicast, which routers and phones often delay or drop.
/// This only needs what joining needs anyway: an ordinary connection to the
/// host's room port.
class LanScanner {
  LanScanner({
    this.port = HostAdvertisementService.defaultPort,
    this.connectTimeout = const Duration(seconds: 1),
    this.concurrency = 128,
    Future<List<String>> Function()? localAddresses,
  }) : _localAddresses = localAddresses ?? _wifiAddresses;

  final int port;
  final Duration connectTimeout;
  final int concurrency;
  final Future<List<String>> Function() _localAddresses;

  /// Wi-Fi, hotspot and wired interfaces. Leaves out mobile data and VPNs,
  /// whose networks are not ours to search.
  static final RegExp _lanInterface = RegExp(r'^(wl|swlan|ap|eth|en|bridge)');

  static Future<List<String>> _wifiAddresses() async {
    final interfaces =
        await NetworkInterface.list(type: InternetAddressType.IPv4);
    return [
      for (final i in interfaces)
        if (_lanInterface.hasMatch(i.name))
          for (final a in i.addresses) a.address,
    ];
  }

  /// The other addresses in the same /24 as [address], which is the size of
  /// home networks and phone hotspots.
  static List<String> neighbours(String address) {
    final prefix = address.substring(0, address.lastIndexOf('.') + 1);
    return [
      for (var i = 1; i < 255; i++)
        if ('$prefix$i' != address) '$prefix$i',
    ];
  }

  /// Asks every neighbour once and returns the rooms that answered.
  Future<List<DiscoveredRoom>> scan() async {
    final targets = {
      for (final a in await _localAddresses()) ...neighbours(a),
    }.toList();
    final rooms = <DiscoveredRoom>[];
    var next = 0;
    Future<void> worker() async {
      while (next < targets.length) {
        final room = await ask(targets[next++], port);
        if (room != null) rooms.add(room);
      }
    }

    await Future.wait([for (var i = 0; i < concurrency; i++) worker()]);
    return rooms;
  }

  /// The room hosted at [host], or null if there is none or it is not
  /// answering.
  Future<DiscoveredRoom?> ask(String host, int port) async {
    final client = HttpClient()..connectionTimeout = connectTimeout;
    client.findProxy = (_) => 'DIRECT';
    try {
      return await _ask(client, host, port).timeout(connectTimeout * 3);
    } on Exception {
      return null; // nobody there, or not a Mysic host
    } finally {
      client.close(force: true);
    }
  }

  Future<DiscoveredRoom?> _ask(HttpClient client, String host, int port) async {
    final request = await client.get(host, port, RoomManager.infoPath);
    final response = await request.close();
    if (response.statusCode != HttpStatus.ok) return null;
    final info = jsonDecode(await utf8.decodeStream(response));
    if (info is! Map || info['app'] != RoomManager.infoApp) return null;
    final name = info['name'], code = info['code'], members = info['members'];
    if (name is! String || code is! String || members is! int) {
      debugPrint('[LAN SCAN] Unexpected answer from $host');
      return null;
    }
    return DiscoveredRoom(
      name: name,
      hostIp: host,
      port: port,
      roomCode: code,
      memberCount: members,
    );
  }
}
