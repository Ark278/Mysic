import 'dart:async';
import 'dart:math';
import 'package:flutter/material.dart';
import '../models/discovered_room.dart';
import '../services/discovery_service.dart';
import '../widgets/room_state_provider.dart';
import '../models/room.dart';
import 'room_screen.dart';

class JoinRoomScreen extends StatefulWidget {
  const JoinRoomScreen({super.key});

  @override
  State<JoinRoomScreen> createState() => _JoinRoomScreenState();
}

class _JoinRoomScreenState extends State<JoinRoomScreen> {
  final DiscoveryService _discovery = DiscoveryService();
  List<DiscoveredRoom> _rooms = [];
  bool _isScanning = true;
  String? _error;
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
          _isScanning = false;
          _error = null;
        });
      }
    }, onError: (Object e) {
      if (mounted) {
        setState(() {
          _isScanning = false;
          _error = 'Failed to start discovery: $e';
        });
      }
    });

    try {
      await _discovery.start();
    } catch (e) {
      if (mounted) {
        setState(() {
          _isScanning = false;
          _error = 'Failed to start discovery: $e';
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
    final roomService = RoomStateProvider.of(context);

    bool rejoined = false;
    try {
      rejoined = await roomService.rejoinOwnRoom(
        host: room.hostIp,
        port: room.port,
      );
    } catch (_) {
      rejoined = false;
    }
    if (rejoined) {
      roomService.setRoomName(room.name);
      if (!mounted) return;
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(builder: (_) => const RoomScreen()),
      );
      return;
    }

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
      if (mounted) {
        setState(() {
          _isScanning = false;
          _error = 'Failed to connect to host: $e';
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
    _discovery.stop();
    await _startDiscovery();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Join Room'),
        elevation: 0,
        backgroundColor: Colors.transparent,
      ),
      extendBodyBehindAppBar: true,
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              theme.colorScheme.primaryContainer.withValues(alpha: 0.3),
              theme.colorScheme.surface,
              theme.colorScheme.secondaryContainer.withValues(alpha: 0.1),
            ],
          ),
        ),
        child: SafeArea(
          child: _buildBody(theme),
        ),
      ),
    );
  }

  Widget _buildBody(ThemeData theme) {
    if (_isScanning) {
      return _buildScanningState(theme);
    }
    if (_error != null) {
      return _buildErrorState(theme);
    }
    if (_rooms.isEmpty) {
      return _buildEmptyState(theme);
    }
    return _buildRoomList(theme);
  }

  Widget _buildScanningState(ThemeData theme) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          CircularProgressIndicator(color: theme.colorScheme.primary),
          const SizedBox(height: 24),
          Text(
            'Scanning for nearby rooms...',
            style: theme.textTheme.bodyLarge?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Make sure the host is on the same network.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildErrorState(ThemeData theme) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: theme.colorScheme.errorContainer.withValues(alpha: 0.5),
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.error_outline_rounded,
              size: 64,
              color: theme.colorScheme.error,
            ),
          ),
          const SizedBox(height: 24),
          Text(
            'Something went wrong',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.bold,
              color: theme.colorScheme.onSurface,
            ),
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            child: Text(
              _error!,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(height: 24),
          FilledButton.tonalIcon(
            onPressed: _scanAgain,
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('Try Again'),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(ThemeData theme) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest
                    .withValues(alpha: 0.5),
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.wifi_find_rounded,
                size: 64,
                color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.4),
              ),
            ),
            const SizedBox(height: 24),
            Text(
              'No rooms found',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.bold,
                color: theme.colorScheme.onSurface,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Make sure both devices are on the same Wi-Fi network\nand the host has an active room.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'On Android 10-11, enable Location permission for this app in Settings.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
              ),
            ),
            const SizedBox(height: 24),
            FilledButton.tonalIcon(
              onPressed: _scanAgain,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Scan Again'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRoomList(ThemeData theme) {
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: _rooms.length,
      itemBuilder: (context, i) {
        final room = _rooms[i];
        return Card(
          margin: const EdgeInsets.symmetric(vertical: 8),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          child: ListTile(
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 20,
              vertical: 12,
            ),
            leading: CircleAvatar(
              backgroundColor: theme.colorScheme.primaryContainer,
              child: Icon(
                Icons.meeting_room_rounded,
                color: theme.colorScheme.primary,
              ),
            ),
            title: Text(
              room.name,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 4),
                Text(
                  '${room.hostIp}:${room.port}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 2),
                Row(
                  children: [
                    Icon(
                      Icons.people_alt_rounded,
                      size: 14,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '${room.memberCount} ${room.memberCount == 1 ? 'user' : 'users'}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ],
            ),
            trailing: Icon(
              Icons.arrow_forward_ios,
              size: 16,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            onTap: () => _enterRoom(room),
          ),
        );
      },
    );
  }
}
