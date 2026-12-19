import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import '../models/file_metadata.dart';
import '../models/room.dart';
import 'file_transfer_service.dart';
import 'room_manager.dart';
import 'host_advertisement_service.dart';

class RoomService extends ChangeNotifier {
  final Map<String, Room> _activeRooms = {};
  Room? _currentRoom;
  bool _isHost = false;
  String _roomName = '';
  RoomManager? _roomManager;
  String? _hostedRoomCode;
  String? _deviceId;
  int? _hostPort;
  Future<void>? _pendingClose;
  final HostAdvertisementService _hostService = HostAdvertisementService();
  final FileTransferService fileTransferService = FileTransferService();

  Map<String, Room> get activeRooms => Map.unmodifiable(_activeRooms);
  Room? get currentRoom => _currentRoom;
  bool get isHost => _isHost;
  String get roomName => _roomName;
  RoomManager? get roomManager => _roomManager;
  String? get hostedRoomCode => _hostedRoomCode;
  int? get hostPort => _hostPort;
  bool get hasActiveServer => _roomManager?.isHost == true;

  String get deviceId {
    _deviceId ??= _generateUserId();
    return _deviceId!;
  }

  final Random _random = Random();
  static const String _allowedChars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';

  String _generateUserId() {
    return List.generate(8, (_) => _random.nextInt(16).toRadixString(16)).join();
  }

  String createRoom({String roomName = ''}) {
    String code;
    do {
      code = List.generate(6, (index) =>
          _allowedChars[_random.nextInt(_allowedChars.length)]).join();
    } while (_activeRooms.containsKey(code));

    final newRoom = Room(code: code, members: ['Host']);
    _activeRooms[code] = newRoom;
    if (!hasActiveServer) {
      _hostedRoomCode = code;
      _isHost = true;
      _roomName = roomName.isNotEmpty ? roomName : 'Room $code';
    }
    notifyListeners();
    return code;
  }

  bool joinRoom(String code) {
    final cleanCode = code.trim().toUpperCase();
    if (_activeRooms.containsKey(cleanCode)) {
      _currentRoom = _activeRooms[cleanCode];
      _isHost = false;
      notifyListeners();
      return true;
    }
    return false;
  }

  void registerRoom(Room room) {
    _activeRooms[room.code] = room;
    notifyListeners();
  }

  void setCurrentRoom(String code) {
    final cleanCode = code.trim().toUpperCase();
    if (_activeRooms.containsKey(cleanCode)) {
      _currentRoom = _activeRooms[cleanCode];
      notifyListeners();
    }
  }

  void setRoomName(String name) {
    _roomName = name;
    notifyListeners();
  }

  void addMember(String name) {
    if (_currentRoom != null) {
      _currentRoom = _currentRoom!.copyWith(
        members: [..._currentRoom!.members, name],
      );
      notifyListeners();
    }
  }

  void startHostAdvertisement({
    required String name,
    required String roomCode,
    int port = 42069,
    int memberCount = 1,
  }) {
    _hostService.start(
      name: name,
      roomCode: roomCode,
      port: port,
      memberCount: memberCount,
    );
  }

  void updateHostAdvertisement(int memberCount) {
    _hostService.updateMemberCount(memberCount);
  }

  void stopHostAdvertisement() {
    _hostService.stop();
  }

  Future<void> initHostRoomManager({
    required int port,
    required String userId,
    required String userName,
    required String roomCode,
  }) async {
    if (hasActiveServer) {
      await endRoom();
    } else if (_roomManager != null) {
      disposeRoomManager();
    }
    // Wait for any previous server on this device to release its port.
    final pending = _pendingClose;
    if (pending != null) await pending;

    _roomManager = await RoomManager.createHost(
      port: port,
      userId: userId,
      userName: userName,
      deviceId: deviceId,
      roomCode: roomCode,
    );
    _hostPort = port;
    _hostedRoomCode = roomCode;
    _wire(userId);
  }

  void _wire(String userId) {
    _roomManager!.addListener(_onRoomManagerChanged);
    _roomManager!.addMessageHandler(fileTransferService.handleRoomMessage);
    fileTransferService.onSendMessage = (msg) => _roomManager?.sendMessage(msg);
    fileTransferService.localUserId = userId;
  }

  Future<void> initClientRoomManager({
    required String host,
    required int port,
    required String userId,
    required String userName,
    required String roomCode,
  }) async {
    if (_roomManager != null) disposeRoomManager();
    _roomManager = await RoomManager.createClient(
      host: host,
      port: port,
      userId: userId,
      userName: userName,
      deviceId: deviceId,
      roomCode: roomCode,
    );
    _wire(userId);
  }

  Future<bool> rejoinOwnServer() async {
    if (_roomManager == null || !_roomManager!.isHost || _hostPort == null) {
      return false;
    }
    try {
      return await rejoinOwnRoom(host: '127.0.0.1', port: _hostPort!);
    } catch (_) {
      return false;
    }
  }

  Future<bool> rejoinOwnRoom({
    required String host,
    required int port,
  }) async {
    if (_roomManager == null || !_roomManager!.isHost) return false;

    _roomManager!.removeListener(_onRoomManagerChanged);
    _roomManager!.addListener(_onRoomManagerChanged);

    final newUserId = _generateUserId();
    await _roomManager!.connectAsClient(
      host: host,
      port: port,
      userId: newUserId,
      userName: 'Host',
      roomCode: _hostedRoomCode ?? '',
    );

    _isHost = true;
    notifyListeners();
    return true;
  }

  Future<FileMetadata> shareFile(File file) async {
    final rm = _roomManager;
    if (rm == null) throw Exception('Not connected to any room');
    final senderIp = rm.isHost ? rm.hostAddress : null;
    return fileTransferService.shareFile(
      file: file,
      senderUserId: rm.userId,
      senderName: rm.userName,
      senderIp: senderIp,
    );
  }

  /// Detaches and disposes the current RoomManager (closing its sockets).
  /// Must not be called from inside the RoomManager's own notifyListeners;
  /// [_onRoomManagerChanged] uses a deferred dispose for that.
  void disposeRoomManager() {
    final rm = _detachRoomManager();
    if (rm == null) return;
    rm.dispose();
    _trackPendingClose(rm.closed);
  }

  /// Unhooks the current RoomManager and nulls [_roomManager] without
  /// disposing it.
  RoomManager? _detachRoomManager() {
    final rm = _roomManager;
    if (rm == null) return null;
    fileTransferService.onSendMessage = null;
    rm.removeMessageHandler(fileTransferService.handleRoomMessage);
    rm.removeListener(_onRoomManagerChanged);
    _roomManager = null;
    return rm;
  }

  void _trackPendingClose(Future<void> f) {
    final prev = _pendingClose;
    final next = prev == null ? f : Future.wait([prev, f]).then((_) {});
    _pendingClose = next;
    next.whenComplete(() {
      if (identical(_pendingClose, next)) _pendingClose = null;
    });
  }

  void _onRoomManagerChanged() {
    final rm = _roomManager;
    if (rm == null) return;
    final hasNoConnection = !rm.hasConnection;
    if (hasNoConnection || (!rm.isHost && _hostPort != null)) {
      fileTransferService.stopSharing();
      _hostPort = null;
      _hostedRoomCode = null;
      _currentRoom = null;
      _isHost = false;
      _roomName = '';
      if (hasNoConnection) {
        // We are inside rm.notifyListeners(): detach now, dispose later.
        _detachRoomManager();
        final closed = Completer<void>();
        _trackPendingClose(closed.future);
        scheduleMicrotask(() {
          rm.dispose();
          closed.complete(rm.closed);
        });
      }
    }
    notifyListeners();
  }

  void leaveCurrentRoom() {
    if (_roomManager?.isHost == true) {
      _isHost = false;
      notifyListeners();
      return;
    }

    disposeRoomManager();
    _currentRoom = null;
    _isHost = false;
    _roomName = '';
    notifyListeners();
  }

  /// Ends the room. State is reset synchronously; the future completes once
  /// the server port is released.
  Future<void> endRoom() {
    final rm = _detachRoomManager();
    if (rm != null) {
      rm.dispose(); // dispose() ends the room (closes clients + server)
      _trackPendingClose(rm.closed);
    }
    stopHostAdvertisement();
    fileTransferService.stopSharing();
    fileTransferService.clearPendingMetadata();
    _hostPort = null;
    _hostedRoomCode = null;
    _currentRoom = null;
    _isHost = false;
    _roomName = '';
    notifyListeners();
    return _pendingClose ?? Future<void>.value();
  }
}
