import 'dart:async';
import 'dart:math';
import 'package:flutter/material.dart';
import '../models/discovered_room.dart';
import '../services/discovery_service.dart';
import '../services/lan_scanner.dart';
import '../theme.dart';
import '../widgets/page_layout.dart';
import '../widgets/room_state_provider.dart';
import '../models/room.dart';
import 'room_screen.dart';

class JoinRoomScreen extends StatefulWidget {
  const JoinRoomScreen({super.key, this.scanner});

  /// Overrides how the Wi-Fi is searched, for tests.
  final LanScanner? scanner;

  @override
  State<JoinRoomScreen> createState() => _JoinRoomScreenState();
}

class _JoinRoomScreenState extends State<JoinRoomScreen> {
  static const _discoveryError =
      'Could not search for rooms. Check that Wi-Fi is on, then try again.';

  late final DiscoveryService _discovery =
      DiscoveryService(scanner: widget.scanner);
  List<DiscoveredRoom> _rooms = [];
  bool _isScanning = true;
  String? _error;

  /// The room being connected to, while joining.
  DiscoveredRoom? _joining;
  StreamSubscription<List<DiscoveredRoom>>? _streamSubscription;

  @override
  void initState() {
    super.initState();
    _startDiscovery();
  }

  Future<void> _startDiscovery() async {
    _streamSubscription?.cancel();
    _streamSubscription = _discovery.roomsStream.listen((rooms) {
      if (mounted) {
        setState(() {
          _rooms = rooms;
          if (rooms.isNotEmpty) _isScanning = false;
          _error = null;
        });
      }
    }, onError: (Object e) {
      debugPrint('[JOIN ROOM] Discovery failed: $e');
      if (mounted) {
        setState(() {
          _isScanning = false;
          _error = _discoveryError;
        });
      }
    });

    try {
      await _discovery.start();
    } catch (e) {
      debugPrint('[JOIN ROOM] Discovery failed: $e');
      if (mounted) {
        setState(() {
          _isScanning = false;
          _error = _discoveryError;
        });
      }
      return;
    }

    Future.delayed(const Duration(seconds: 8), () {
      if (mounted && _isScanning) {
        setState(() {
          _isScanning = false;
        });
      }
    });
  }

  @override
  void dispose() {
    _streamSubscription?.cancel();
    _discovery.dispose();
    super.dispose();
  }

  Future<void> _enterRoom(DiscoveredRoom room) async {
    if (_joining != null) return;
    setState(() => _joining = room);
    final roomService = RoomStateProvider.of(context);

    roomService.registerRoom(Room(code: room.roomCode, members: ['You']));
    roomService.joinRoom(room.roomCode);
    roomService.setRoomName(room.name);

    final userId = _generateUserId();
    try {
      await roomService.initClientRoomManager(
        host: room.hostIp,
        port: room.port,
        userId: userId,
        userName: 'You',
        roomCode: room.roomCode,
      );
    } catch (e) {
      debugPrint('[JOIN ROOM] Failed to connect to host: $e');
      if (mounted) {
        setState(() {
          _joining = null;
          _isScanning = false;
          _error = 'Could not connect to ${room.name}. Check that both phones '
              'are on the same Wi-Fi, then try again.';
        });
      }
      return;
    }

    if (!mounted) return;
    Navigator.pushReplacement(
      context,
      MaterialPageRoute(builder: (_) => const RoomScreen()),
    );
  }

  String _generateUserId() {
    final random = Random();
    return List.generate(8, (_) => random.nextInt(16).toRadixString(16)).join();
  }

  Future<void> _scanAgain() async {
    setState(() {
      _isScanning = true;
      _error = null;
      _rooms = [];
    });
    await _startDiscovery();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Join Room')),
      body: SafeArea(child: _buildBody()),
    );
  }

  Widget _buildBody() {
    if (_isScanning) {
      return const StatusMessage(
        leading: CircularProgressIndicator(),
        title: 'Scanning for nearby rooms...',
        message: 'Stay on the same Wi-Fi as the host.',
      );
    }
    final error = _error;
    if (error != null) {
      return StatusMessage(
        title: 'Something went wrong',
        message: error,
        action: FilledButton(
          onPressed: _scanAgain,
          child: const Text('Try Again'),
        ),
      );
    }
    if (_rooms.isEmpty) {
      return StatusMessage(
        title: 'No rooms found',
        message: 'Check that the host has a room open and that both phones are '
            'on the same Wi-Fi.\n\nOn Android 10 or 11, also allow Location for '
            'this app in Settings.',
        action: FilledButton(
          onPressed: _scanAgain,
          child: const Text('Scan Again'),
        ),
      );
    }
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: kContentWidth),
        child: ListView.separated(
          padding: const EdgeInsets.symmetric(vertical: 8),
          itemCount: _rooms.length,
          separatorBuilder: (_, _) => const Divider(
              height: 1, indent: kPagePadding, endIndent: kPagePadding),
          itemBuilder: (context, i) => _buildRoom(_rooms[i]),
        ),
      ),
    );
  }

  Widget _buildRoom(DiscoveredRoom room) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    return ListTile(
      contentPadding:
          const EdgeInsets.symmetric(horizontal: kPagePadding, vertical: 8),
      title: Text(
        room.name,
        style: theme.textTheme.titleLarge,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        'Code ${room.roomCode}, '
        '${room.memberCount} ${room.memberCount == 1 ? 'person' : 'people'}',
        style: theme.textTheme.bodyMedium?.copyWith(color: muted),
      ),
      trailing: _joining == room
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Icon(Icons.chevron_right_rounded, color: muted),
      onTap: _joining == null ? () => _enterRoom(room) : null,
    );
  }
}
