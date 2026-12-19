// ignore_for_file: avoid_print

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'package:room_manager/models/room_user.dart';

/// Receives a decoded `{type, payload}` room message.
///
/// Messages relayed by the host (and messages the host sends itself) carry a
/// top-level `from` field with the sender's userId, stamped by the host, so it
/// cannot be spoofed by clients. Room/file control messages (see
/// [RoomManager.internalTypes]) are delivered without `from`.
typedef RoomMessageHandler = void Function(Map<String, dynamic> message);

/// Host-only hook that sees every non-internal message from a joined client,
/// before it is relayed. Return `true` to consume it: it is then neither
/// relayed to other clients nor delivered to the host's [RoomMessageHandler]s.
/// Reply to just that client with [RoomManager.sendToClient].
typedef HostMessageHook = bool Function(
    String senderUserId, Map<String, dynamic> message);

/// Message routing (host = device that owns the server):
///
/// * Client -> host, internal types ([internalTypes]): handled as before
///   (room membership, FILE_METADATA relay, FILE_TRANSFER_STATUS routing).
/// * Client -> host, any other type: stamped with `from`, offered to each
///   [HostMessageHook] (first one returning true consumes it). Otherwise it
///   is relayed to every other client (not back to the sender) and delivered
///   to the host's local handlers.
/// * Host [sendMessage] (host has no own client socket): sent to all clients;
///   non-internal types are also delivered to the host's local handlers, so a
///   host-side hub sees commands from the host's own UI.
/// * Client [sendMessage]: goes to the host only; it is not echoed back to the
///   sender's own handlers.
/// * Host that re-joined its own server as a client ([connectAsClient]):
///   messages from other clients reach the host's handlers through its own
///   client socket; its own messages reach them through the server path.
class RoomManager extends ChangeNotifier {
  /// Types the room/file layer handles itself. They are never passed to
  /// [HostMessageHook]s and never get the generic relay.
  static const Set<String> internalTypes = {
    'ROOM_STATE',
    'JOIN_ROOM',
    'JOIN_REJECTED',
    'LEAVE_ROOM',
    'FILE_METADATA',
    'FILE_TRANSFER_STATUS',
  };

  HttpServer? _server;
  WebSocket? _socket;
  final Map<String, WebSocket> _clients = {};
  final Map<WebSocket, String> _clientAddresses = {};
  final List<RoomUser> _users = [];
  final String _userId;
  final String _userName;
  final String _deviceId;
  final String _originalHostDeviceId;

  String? _hostIp;
  String? _hostAddress;

  final List<RoomMessageHandler> _handlers = [];
  final List<HostMessageHook> _hostHooks = [];
  Future<void>? _closeFuture;
  bool _disposed = false;

  String? _roomCode;

  RoomManager._({
    required String userId,
    required String userName,
    required String deviceId,
  })  : _userId = userId,
      _userName = userName,
      _deviceId = deviceId,
      _originalHostDeviceId = deviceId;

  List<RoomUser> get users => List.unmodifiable(_users);
  String get userId => _userId;
  String get userName => _userName;
  String get deviceId => _deviceId;
  bool get isHost => _server != null;
  bool get hasConnection => isHost || _socket != null;
  String? get hostIp => _hostIp;
  String? get hostAddress => _hostAddress;
  String? get roomCode => _roomCode;

  /// Completes once the server and sockets closed by the last [endRoom],
  /// [leaveRoom] or [dispose] are fully closed (the port can be re-bound).
  Future<void> get closed => _closeFuture ?? Future<void>.value();

  /// Subscribes [handler] to room messages delivered to this device.
  /// Returns a function that unsubscribes it.
  VoidCallback addMessageHandler(RoomMessageHandler handler) {
    _handlers.add(handler);
    return () => removeMessageHandler(handler);
  }

  void removeMessageHandler(RoomMessageHandler handler) {
    _handlers.remove(handler);
  }

  /// Host only: see [HostMessageHook]. Returns an unsubscribe function.
  VoidCallback addHostHook(HostMessageHook hook) {
    _hostHooks.add(hook);
    return () => _hostHooks.remove(hook);
  }

  void removeHostHook(HostMessageHook hook) {
    _hostHooks.remove(hook);
  }

  void _deliverLocal(Map<String, dynamic> message) {
    for (final h in List<RoomMessageHandler>.of(_handlers)) {
      try {
        h(message);
      } catch (e, s) {
        print('[MESSAGE HANDLER ERROR] type=${message['type']} error=$e\n$s');
      }
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  String? _userIdForSocket(WebSocket socket) {
    for (final e in _clients.entries) {
      if (e.value == socket) return e.key;
    }
    return null;
  }

  static Future<RoomManager> createHost({
    required int port,
    required String userId,
    required String userName,
    required String deviceId,
    required String roomCode,
  }) async {
    final manager = RoomManager._(
      userId: userId,
      userName: userName,
      deviceId: deviceId,
    );
    manager._roomCode = roomCode;
    manager._users.add(RoomUser(
      id: userId,
      name: userName,
      isHost: true,
      deviceId: deviceId,
    ));

    manager._server = await HttpServer.bind(
      InternetAddress.anyIPv4,
      port,
    );

    await _resolveHostAddress(manager);

    manager._transformAndListen();
    manager._notify();
    return manager;
  }

  static Future<void> _resolveHostAddress(RoomManager manager) async {
    print('[HOST ADDRESS RESOLVE] Scanning network interfaces...');
    try {
      final interfaces = await NetworkInterface.list();
      print('  Found ${interfaces.length} interface(s)');
      String? best;
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          print('  Interface: ${iface.name} addr=${addr.address} type=${addr.type} loopback=${addr.isLoopback}');
          if (addr.type == InternetAddressType.IPv4 && !addr.isLoopback) {
            final ip = addr.address;
            if (best == null ||
                ip.startsWith('192.168.') ||
                (ip.startsWith('10.') && !best.startsWith('192.168.')) ||
                (ip.startsWith('172.') && !best.startsWith('192.168.') && !best.startsWith('10.'))) {
              print('  -> Selected candidate: $ip (was: $best)');
              best = ip;
            }
          }
        }
      }
      manager._hostAddress = best;
      print('  Best candidate: $best');
    } catch (e) {
      print('  Error resolving interfaces: $e');
    }
    manager._hostAddress ??= '127.0.0.1';
    print('  Final _hostAddress: ${manager._hostAddress}');
  }

  static Future<RoomManager> createClient({
    required String host,
    required int port,
    required String userId,
    required String userName,
    required String deviceId,
    required String roomCode,
  }) async {
    final manager = RoomManager._(
      userId: userId,
      userName: userName,
      deviceId: deviceId,
    );
    manager._hostIp = host;
    manager._roomCode = roomCode;
    manager._users.add(RoomUser(id: userId, name: userName, deviceId: deviceId));

    manager._socket = await WebSocket.connect('ws://$host:$port');
    manager._listenOnSocket(manager._socket!);

    manager._send({
      'type': 'JOIN_ROOM',
      'payload': {
        'userId': userId,
        'userName': userName,
        'deviceId': deviceId,
        'roomCode': roomCode,
      },
    });

    manager._notify();
    return manager;
  }

  Future<void> connectAsClient({
    required String host,
    required int port,
    required String userId,
    required String userName,
    required String roomCode,
  }) async {
    await _socket?.close();
    _socket = await WebSocket.connect('ws://$host:$port');
    _listenOnSocket(_socket!);

    _send({
      'type': 'JOIN_ROOM',
      'payload': {
        'userId': userId,
        'userName': userName,
        'deviceId': _deviceId,
        'roomCode': roomCode,
      },
    });

    _notify();
  }

  void _transformAndListen() {
    if (_server == null) return;

    _server!.listen((request) {
      if (WebSocketTransformer.isUpgradeRequest(request)) {
        final addr = request.connectionInfo?.remoteAddress.address;
        WebSocketTransformer.upgrade(request).then((webSocket) {
          if (_server == null) {
            webSocket.close();
            return;
          }
          if (addr != null) _clientAddresses[webSocket] = addr;
          _listenOnSocket(webSocket);
        });
      }
    });
  }

  void _listenOnSocket(WebSocket socket) {
    socket.listen(
      (data) {
        _onMessage(socket, data);
      },
      onDone: () {
        _removeSocket(socket);
      },
      onError: (error) {
        _removeSocket(socket);
      },
    );
  }

  void _removeSocket(WebSocket socket) {
    _clientAddresses.remove(socket);
    
    if (socket == _socket) {
      print('[CLIENT DISCONNECTED] Client connection to host closed.');
      _socket = null;
      if (_server == null) {
        _users.clear();
      }
      _notify();
      return;
    }

    final entry = _clients.entries.where((e) => e.value == socket);
    if (entry.isNotEmpty) {
      final userId = entry.first.key;
      final wasHost = _users.where((u) => u.id == userId).any((u) => u.isHost);
      _clients.remove(userId);
      _users.removeWhere((u) => u.id == userId);

      if (wasHost && _users.isNotEmpty) {
        _users[0] = RoomUser(
          id: _users[0].id,
          name: _users[0].name,
          isHost: true,
          deviceId: _users[0].deviceId,
        );
      }

      _broadcastState();
      _checkAutoTerminate();
    }
  }

  void _checkAutoTerminate() {
    if (_server != null && _users.isEmpty) {
      endRoom();
    }
  }

  void _onMessage(WebSocket socket, dynamic data) {
    final message = jsonDecode(data as String);
    final type = message['type'] as String?;
    final payload = message['payload'] as Map<String, dynamic>?;
    if (type == null || payload == null) return;

    if (type == 'ROOM_STATE') {
      final usersData = payload['users'] as List<dynamic>?;
      if (usersData != null) {
        _users.clear();
        for (final u in usersData) {
          _users.add(RoomUser(
            id: u['id'] as String,
            name: u['name'] as String,
            isHost: u['isHost'] as bool,
            deviceId: u['deviceId'] as String? ?? '',
          ));
        }
        _notify();
      }
      return;
    }

    if (type == 'JOIN_ROOM') {
      if (_server == null) return;
      final userId = payload['userId'] as String?;
      if (userId == null) return;
      final clientCode = payload['roomCode'] as String?;
      if (clientCode != _roomCode) {
        print('[REJECTED] Client $userId tried to join with invalid roomCode: $clientCode');
        socket.add(jsonEncode({
          'type': 'JOIN_REJECTED',
          'payload': {'reason': 'Invalid room code'}
        }));
        socket.close();
        return;
      }
      final userName = payload['userName'] as String? ?? userId;
      final deviceId = payload['deviceId'] as String? ?? '';
      final isHost = deviceId.isNotEmpty && deviceId == _originalHostDeviceId;

      if (isHost) {
        for (int i = 0; i < _users.length; i++) {
          _users[i] = RoomUser(
            id: _users[i].id,
            name: _users[i].name,
            isHost: false,
            deviceId: _users[i].deviceId,
          );
        }
      }

      // Evict stale entries with the same deviceId (reconnection from same device)
      if (deviceId.isNotEmpty) {
        final existingUsers = _users.where((u) => u.deviceId == deviceId).toList();
        for (final u in existingUsers) {
          print('[JOIN_ROOM] Removing stale entry for deviceId=${u.deviceId} userId=${u.id}');
          _users.remove(u);
          final oldSocket = _clients.remove(u.id);
          if (oldSocket != null && oldSocket != socket) {
            _clientAddresses.remove(oldSocket);
            try { oldSocket.close(); } catch (_) {}
          }
        }
      }

      // Evict stale entry with the same userId (same user reconnecting with new socket)
      if (_clients.containsKey(userId)) {
        print('[JOIN_ROOM] Removing stale socket for userId=$userId');
        final oldSocket = _clients.remove(userId);
        _users.removeWhere((u) => u.id == userId);
        if (oldSocket != null && oldSocket != socket) {
          _clientAddresses.remove(oldSocket);
          try { oldSocket.close(); } catch (_) {}
        }
      }

      _clients[userId] = socket;
      _users.add(RoomUser(
        id: userId,
        name: userName,
        isHost: isHost,
        deviceId: deviceId,
      ));
      _broadcastState();
      return;
    }

    if (type == 'LEAVE_ROOM') {
      if (_server == null) return;
      final userId = payload['userId'] as String?;
      if (userId == null) return;
      final wasHost = _users.where((u) => u.id == userId).any((u) => u.isHost);
      _clients.remove(userId);
      _users.removeWhere((u) => u.id == userId);

      if (wasHost && _users.isNotEmpty) {
        _users[0] = RoomUser(
          id: _users[0].id,
          name: _users[0].name,
          isHost: true,
          deviceId: _users[0].deviceId,
        );
      }

      _clientAddresses.remove(socket);
      try { socket.close(); } catch (_) {}

      _broadcastState();
      _checkAutoTerminate();
      return;
    }

    if (type == 'FILE_METADATA') {
      if (_server != null && socket != _socket) {
        final senderUserId = payload['senderUserId'] as String?;
        if (senderUserId == null) return;

        if (_clientAddresses.containsKey(socket)) {
          print('  Socket FOUND in _clientAddresses (${_clientAddresses.length} entries)');
        } else {
          print('  Socket NOT in _clientAddresses! keys=${_clientAddresses.keys.length}');
          for (final k in _clientAddresses.keys) {
            print('    - ${k.hashCode}');
          }
          print('  Searching socket=${socket.hashCode}');
        }

        final raw = _clientAddresses[socket];
        final isLoopback = raw == null || raw == '127.0.0.1' || raw == '::1' || raw == 'localhost';
        final finalIp = isLoopback ? (_hostAddress ?? raw) : raw;

        print('[RELAY] type=FILE_METADATA');
        print('  senderUserId: $senderUserId');
        print('  raw address from socket: $raw');
        print('  isLoopback: $isLoopback');
        print('  _hostAddress: $_hostAddress');
        print('  final senderIp: $finalIp');

        payload['senderIp'] = finalIp;

        final encoded = jsonEncode({'type': 'FILE_METADATA', 'payload': payload});
        int relayed = 0;
        for (final entry in _clients.entries) {
          if (entry.key != senderUserId) {
            entry.value.add(encoded);
            relayed++;
          }
        }
        print('  Relayed to $relayed client(s)');
        if (senderUserId != _userId && _socket == null) {
          print('  Processing locally for host (no client socket)');
          _deliverLocal(message);
        }
        return;
      } else {
        print('[CLIENT RECEIVED] type=FILE_METADATA (passing to message handlers)');
      }
    }

    if (type == 'FILE_TRANSFER_STATUS') {
      if (_server != null && socket != _socket) {
        final senderUserId = payload['senderUserId'] as String?;
        if (senderUserId == null) return;
        print('[RELAY] type=FILE_TRANSFER_STATUS senderUserId=$senderUserId');
        if (_clients.containsKey(senderUserId)) {
          if (_clients[senderUserId] == socket) {
            print('  Message already reached sender — processing locally');
            _deliverLocal(message);
          } else {
            print('  Routing to sender via sendToClient');
            sendToClient(senderUserId, message);
          }
        } else {
          print('  Sender not connected — processing locally');
          _deliverLocal(message);
        }
        return;
      } else {
        print('[CLIENT RECEIVED] type=FILE_TRANSFER_STATUS (passing to message handlers)');
      }
    }

    if (_server != null && socket != _socket && !internalTypes.contains(type)) {
      _hostDispatch(socket, message);
      return;
    }

    _deliverLocal(message);
  }

  /// Host side: a non-internal message from a client socket.
  void _hostDispatch(WebSocket socket, Map<String, dynamic> message) {
    final sender = _userIdForSocket(socket);
    if (sender == null) {
      print('[HOST] Dropping ${message['type']} from a socket that has not joined');
      return;
    }
    message['from'] = sender;

    for (final hook in List<HostMessageHook>.of(_hostHooks)) {
      try {
        if (hook(sender, message)) return;
      } catch (e, s) {
        print('[HOST HOOK ERROR] type=${message['type']} error=$e\n$s');
      }
    }

    final encoded = jsonEncode(message);
    for (final client in _clients.values) {
      if (client == socket) continue;
      try {
        client.add(encoded);
      } catch (_) {}
    }

    // With its own client socket the host gets relays through that socket;
    // only its own messages need the direct path.
    final fromOwnDevice =
        _users.any((u) => u.id == sender && u.deviceId == _deviceId);
    if (_socket == null || fromOwnDevice) _deliverLocal(message);
  }

  void _broadcastState() {
    final message = jsonEncode({
      'type': 'ROOM_STATE',
      'payload': {
        'users': _users
            .map((u) => {
                  'id': u.id,
                  'name': u.name,
                  'isHost': u.isHost,
                  'deviceId': u.deviceId,
                })
            .toList(),
      },
    });
    for (final client in _clients.values) {
      try {
        client.add(message);
      } catch (_) {}
    }
    _notify();
  }

  void sendToAll(Map<String, dynamic> message) {
    final encoded = jsonEncode(message);
    for (final client in _clients.values) {
      try {
        client.add(encoded);
      } catch (_) {}
    }
  }

  void sendToClient(String userId, Map<String, dynamic> message) {
    final socket = _clients[userId];
    if (socket != null) {
      socket.add(jsonEncode(message));
    }
  }

  /// Client: sends to the host. Host: sends to every client and, for
  /// non-internal types, also delivers to this device's own handlers (with
  /// `from` set to the host's userId). See the class doc.
  void sendMessage(Map<String, dynamic> message) {
    if (_socket != null) {
      _socket!.add(jsonEncode(message));
      return;
    }
    if (_server == null) return;
    final type = message['type'];
    if (internalTypes.contains(type)) {
      sendToAll(message);
      return;
    }
    final stamped = {...message, 'from': _userId};
    sendToAll(stamped);
    _deliverLocal(stamped);
  }

  void _send(Map<String, dynamic> message) {
    _socket?.add(jsonEncode(message));
  }

  void leaveRoom() {
    if (_server != null) {
      if (_clients.isNotEmpty) {
        _users.removeWhere((u) => u.id == _userId);

        if (_users.isNotEmpty && !_users.any((u) => u.isHost)) {
          _users[0] = RoomUser(
            id: _users[0].id,
            name: _users[0].name,
            isHost: true,
            deviceId: _users[0].deviceId,
          );
        }

        _broadcastState();
        _checkAutoTerminate();
      } else {
        final server = _server;
        _server = null;
        _clients.clear();
        _users.clear();
        if (server != null) {
          _trackClose(server.close(force: true));
        }
      }

      _socket?.close();
      _socket = null;
    } else {
      _send({
        'type': 'LEAVE_ROOM',
        'payload': {'userId': _userId, 'deviceId': _deviceId},
      });
      _socket?.close();
      _socket = null;
      _users.clear();
    }
    _notify();
  }

  /// Closes every client socket (so clients see onDone), the own client
  /// socket and the server. State is cleared synchronously; the returned
  /// future (also [closed]) completes when the server port is released.
  Future<void> endRoom() {
    final sockets = <WebSocket>{
      ..._clients.values,
      ..._clientAddresses.keys,
      ?_socket,
    };
    final server = _server;
    _socket = null;
    _server = null;
    _clients.clear();
    _clientAddresses.clear();
    _users.clear();

    for (final s in sockets) {
      _trackClose(s.close().timeout(const Duration(seconds: 1),
          onTimeout: () => null));
    }
    if (server != null) _trackClose(server.close(force: true));
    _notify();
    return closed;
  }

  void _trackClose(Future<dynamic> f) {
    final prev = _closeFuture;
    final next = f.then<void>((_) {}, onError: (_) {});
    _closeFuture = prev == null ? next : Future.wait([prev, next]).then((_) {});
  }

  bool hasUserId(String id) => _users.any((u) => u.id == id);

  void refreshState() {
    _broadcastState();
  }

  @override
  void dispose() {
    endRoom();
    _handlers.clear();
    _hostHooks.clear();
    _disposed = true;
    super.dispose();
  }
}
