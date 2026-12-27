import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import '../models/file_metadata.dart';
import '../models/room.dart';
import '../player/playback_hub.dart';
import '../player/playback_service.dart';
import '../player/playlist_service.dart';
import '../player/sync_player.dart';
import '../sync/offset_store.dart';
import 'file_transfer_service.dart';
import 'room_manager.dart';
import 'host_advertisement_service.dart';

class RoomService extends ChangeNotifier {
  /// [audioBackendFactory] creates the audio engine for each room's
  /// [PlaybackService] (default: just_audio). [offsetStore] overrides the
  /// persisted per-device offset (otherwise loaded once, lazily).
  RoomService({
    AudioBackend Function()? audioBackendFactory,
    OffsetStore? offsetStore,
    this.reconnectWindow = const Duration(seconds: 20),
  }) : _audioBackendFactory = audioBackendFactory ?? JustAudioBackend.new,
       _offsetStore = offsetStore;

  /// How long a client tries to get back in after losing the host.
  final Duration reconnectWindow;

  /// Whether this device lost the host and is trying to get back in.
  bool get isReconnecting => _roomManager?.isReconnecting ?? false;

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
  final AudioBackend Function() _audioBackendFactory;
  OffsetStore? _offsetStore;
  Future<OffsetStore>? _offsetStoreLoading;
  PlaybackHub? _playbackHub;
  PlaybackService? _playbackService;
  PlaylistService? _playlist;

  /// The synchronized player for the current room (null when not in one).
  PlaybackService? get playbackService => _playbackService;

  /// The room's shared playlist (null when not in a room).
  PlaylistService? get playlist => _playlist;

  /// The host's playback authority (null unless hosting).
  PlaybackHub? get playbackHub => _playbackHub;

  /// The device's manual offset store, loaded once per app.
  Future<OffsetStore> loadOffsetStore() {
    final existing = _offsetStore;
    if (existing != null) return Future.value(existing);
    return _offsetStoreLoading ??= OffsetStore.load()
        .catchError((Object e) {
          debugPrint('[ROOM SERVICE] Offset store unavailable ($e); using 0');
          return OffsetStore(persistence: _MemoryOffsetPersistence());
        })
        .then((store) => _offsetStore ??= store);
  }

  Map<String, Room> get activeRooms => Map.unmodifiable(_activeRooms);
  Room? get currentRoom => _currentRoom;
  bool get isHost => _isHost;
  String get roomName => _roomName;
  RoomManager? get roomManager => _roomManager;
  String? get hostedRoomCode => _hostedRoomCode;
  int? get hostPort => _hostPort;
  bool get hasActiveServer => _roomManager?.isHost == true;

  /// Why this device was last put out of a room it had joined as a client:
  /// [endReasonHostEnded] or [endReasonLostConnection]. Null after leaving
  /// voluntarily, while hosting, and once a new room is entered.
  String? get lastEndReason => _lastEndReason;
  String? _lastEndReason;

  static const String endReasonHostEnded = 'Host ended the room';
  static const String endReasonLostConnection = 'Lost connection to host';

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
    _hostedRoomCode = code;
    _isHost = true;
    _roomName = roomName.isNotEmpty ? roomName : 'Room $code';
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
      roomName: _roomName,
    );
    _hostPort = port;
    _hostedRoomCode = roomCode;
    _lastEndReason = null;
    _wire(userId, host: true);
  }

  void _wire(String userId, {required bool host}) {
    final rm = _roomManager!;
    rm.addListener(_onRoomManagerChanged);
    rm.addMessageHandler(fileTransferService.handleRoomMessage);
    fileTransferService.onSendMessage = (msg) => _roomManager?.sendMessage(msg);
    fileTransferService.localUserId = userId;

    // Handlers must be registered synchronously, before the first PLAYER_STATE
    // or CLOCK_PONG can arrive.
    final hub = host ? PlaybackHub(roomManager: rm) : null;
    final playback = PlaybackService(
      roomManager: rm,
      files: fileTransferService,
      backend: _audioBackendFactory(),
      hub: hub,
      offsetStore: _offsetStore,
    );
    _playbackHub = hub;
    _playbackService = playback;
    _playlist = PlaylistService(
      roomManager: rm,
      files: fileTransferService,
      playback: playback,
      hub: hub,
    );
    if (_offsetStore == null) {
      loadOffsetStore().then((store) {
        if (identical(_playbackService, playback)) {
          playback.attachOffsetStore(store);
        }
      });
    }
  }

  void _disposePlayback() {
    _playlist?.dispose();
    _playlist = null;
    _playbackService?.dispose();
    _playbackHub?.dispose();
    _playbackService = null;
    _playbackHub = null;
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
      reconnectWindow: reconnectWindow,
    );
    _lastEndReason = null;
    _wire(userId, host: false);
  }

  /// Shares [file] with the room, which adds it to the playlist.
  Future<FileMetadata> shareFile(File file) async {
    final rm = _roomManager;
    if (rm == null) throw Exception('Not connected to any room');
    final senderIp = rm.isHost ? rm.hostAddress : null;
    final metadata = await fileTransferService.shareFile(
      file: file,
      senderUserId: rm.userId,
      senderName: rm.userName,
      senderIp: senderIp,
    );
    // The host adds what others share when their announcement arrives.
    if (rm.isHost && identical(rm, _roomManager)) _playlist?.add(metadata);
    return metadata;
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
    _disposePlayback();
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
    if (!rm.hasConnection) {
      // The room is over for this device: the host ended it, the connection
      // to the host dropped, or this device left / ended it itself.
      if (rm.leftLocally || !rm.isClient) {
        _lastEndReason = null;
      } else if (rm.roomEndedReason != null) {
        _lastEndReason = endReasonHostEnded;
      } else {
        _lastEndReason = endReasonLostConnection;
      }
      if (!rm.isClient) stopHostAdvertisement();
      fileTransferService.stopSharing();
      _hostPort = null;
      _hostedRoomCode = null;
      _currentRoom = null;
      _isHost = false;
      _roomName = '';
      // We are inside rm.notifyListeners(): detach now, dispose later.
      _detachRoomManager();
      final closed = Completer<void>();
      _trackPendingClose(closed.future);
      scheduleMicrotask(() {
        rm.dispose();
        closed.complete(rm.closed);
      });
    }
    notifyListeners();
  }

  /// Leaves the current room. On the host this ends the room for everyone
  /// ([endRoom]); a client tells the host and disconnects. A no-op for the
  /// connection when there is none (e.g. the host already ended the room),
  /// so [lastEndReason] is kept.
  void leaveCurrentRoom() {
    final rm = _roomManager;
    if (rm != null && rm.isHost) {
      endRoom();
      return;
    }
    if (rm != null) {
      _lastEndReason = null;
      // Sends LEAVE_ROOM; the resulting notification detaches [rm].
      rm.leaveRoom();
      disposeRoomManager();
    }
    _currentRoom = null;
    _isHost = false;
    _roomName = '';
    notifyListeners();
  }

  /// Ends the room: clients get `ROOM_ENDED` and are disconnected, the
  /// server is closed, advertising and file sharing stop. State is reset synchronously; the future completes once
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
    _lastEndReason = null;
    _hostPort = null;
    _hostedRoomCode = null;
    _currentRoom = null;
    _isHost = false;
    _roomName = '';
    notifyListeners();
    return _pendingClose ?? Future<void>.value();
  }
}

class _MemoryOffsetPersistence implements OffsetPersistence {
  final Map<String, int> _values = {};

  @override
  Future<int?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, int value) async => _values[key] = value;
}
