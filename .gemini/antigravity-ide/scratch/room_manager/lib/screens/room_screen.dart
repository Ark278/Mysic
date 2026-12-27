import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/room_user.dart';
import '../services/room_service.dart';
import '../services/screen_awake.dart';
import '../widgets/names.dart';
import '../widgets/page_layout.dart';
import '../widgets/player_panel.dart';
import '../widgets/playlist_section.dart';
import '../widgets/room_state_provider.dart';
import 'file_picker_screen.dart';

class RoomScreen extends StatefulWidget {
  const RoomScreen({super.key});

  @override
  State<RoomScreen> createState() => _RoomScreenState();
}

class _RoomScreenState extends State<RoomScreen> {
  late RoomService _roomService;
  bool _adStarted = false;
  bool _subscribed = false;
  bool _wasInRoom = false;
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    ScreenAwake.set(true);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final service = RoomStateProvider.of(context);
    if (_subscribed && identical(service, _roomService)) return;
    if (_subscribed) _unsubscribe();
    _roomService = service;
    _wasInRoom = _roomService.currentRoom != null;
    _startHostAdvertisementIfNeeded();
    _roomService.fileTransferService.addListener(_onTransferChanged);
    _roomService.addListener(_onRoomChanged);
    _subscribed = true;
  }

  void _unsubscribe() {
    _roomService.removeListener(_onRoomChanged);
    _roomService.fileTransferService.removeListener(_onTransferChanged);
  }

  @override
  void dispose() {
    if (_subscribed) _unsubscribe();
    _roomService.stopHostAdvertisement();
    _adStarted = false;
    ScreenAwake.set(false);
    // Leaving as host ends the room for everyone. leaveCurrentRoom()
    // notifies listeners; the tree is locked during dispose, so leave once
    // the current frame's work is done.
    scheduleMicrotask(_roomService.leaveCurrentRoom);
    super.dispose();
  }

  /// A client whose room ended (host left or connection lost) goes back
  /// home and is told why.
  void _onRoomChanged() {
    final inRoom = _roomService.currentRoom != null;
    if (inRoom) {
      _wasInRoom = true;
      return;
    }
    final reason = _roomService.lastEndReason;
    if (!_wasInRoom || reason == null || _closing || !mounted) return;
    _closing = true;
    final messenger = ScaffoldMessenger.maybeOf(context);
    // Also close whatever is open on top of the room (share screen, sheet).
    final route = ModalRoute.of(context);
    Navigator.of(context)
      ..popUntil((r) => r == route)
      ..pop();
    messenger?.showSnackBar(SnackBar(content: Text(reason)));
  }

  void _onTransferChanged() {
    if (mounted) setState(() {});
  }

  void _startHostAdvertisementIfNeeded() {
    if (_adStarted) return;
    final room = _roomService.currentRoom;
    if (_roomService.isHost && room != null) {
      _adStarted = true;
      final memberCount = _roomService.roomManager?.users.length ?? room.members.length;
      _roomService.startHostAdvertisement(
        name: _roomService.roomName,
        roomCode: room.code,
        memberCount: memberCount,
      );
    }
  }

  void _leaveRoom() {
    if (_closing) return;
    _closing = true;
    // Host: ends the room for everyone. Client: leaves it.
    _roomService.leaveCurrentRoom();
    Navigator.pop(context);
  }

  void _openFilePicker() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const FilePickerScreen()),
    );
  }

  void _copyCode(String code) {
    Clipboard.setData(ClipboardData(text: code));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Room code $code copied'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final room = _roomService.currentRoom;

    if (room == null) {
      return Scaffold(
        body: StatusMessage(
          title: 'This room is closed',
          message: 'Go back to create a room or join another one.',
          action: FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Back to Home'),
          ),
        ),
      );
    }

    final playback = _roomService.playbackService;
    final playlist = _roomService.playlist;
    final users = _roomService.roomManager?.users ?? const <RoomUser>[];
    final myId = _roomService.roomManager?.userId;

    final player = playback == null
        ? null
        : PlayerPanel(
            playback: playback,
            playlist: playlist,
            loadOffsetStore: _roomService.loadOffsetStore,
          );
    final details = [
      if (playlist != null && playback != null)
        PlaylistSection(
          playlist: playlist,
          playback: playback,
          files: _roomService.fileTransferService,
          users: users,
          myId: myId,
        ),
      _buildMembers(theme, users, myId),
    ];
    // Sharing is the main step only until there is something to play.
    final share = playlist == null
        ? _buildShare(theme, false)
        : ListenableBuilder(
            listenable: playlist,
            builder: (_, _) => _buildShare(theme, playlist.items.isNotEmpty),
          );
    final wide = MediaQuery.sizeOf(context).width >= 840;

    return Scaffold(
      appBar: AppBar(
        title: Text(_roomService.roomName.isNotEmpty
            ? _roomService.roomName
            : 'Room'),
        leading: IconButton(
          icon: const Icon(Icons.logout_rounded),
          tooltip: 'Leave Room',
          onPressed: _leaveRoom,
        ),
        actions: [
          Tooltip(
            message: 'Copy room code',
            child: TextButton(
              onPressed: () => _copyCode(room.code),
              style: TextButton.styleFrom(
                foregroundColor: theme.colorScheme.onSurfaceVariant,
              ),
              child: Text(room.code, style: const TextStyle(letterSpacing: 1.5)),
            ),
          ),
          const SizedBox(width: 8),
        ],
        bottom: _roomService.isReconnecting
            ? PreferredSize(
                preferredSize: const Size.fromHeight(36),
                child: Column(
                  children: [
                    Text('Connection lost. Reconnecting…',
                        style: theme.textTheme.bodyMedium),
                    const SizedBox(height: 8),
                    const LinearProgressIndicator(minHeight: 2),
                  ],
                ),
              )
            : null,
      ),
      body: wide
          ? PageLayout(
              maxWidth: 1040,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (player != null) ...[
                      Expanded(flex: 3, child: player),
                      const SizedBox(width: 48),
                    ],
                    Expanded(
                      flex: 2,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [share, const SizedBox(height: 28), ...details],
                      ),
                    ),
                  ],
                ),
              ],
            )
          : PageLayout(
              action: share,
              children: [
                if (player != null) ...[player, const SizedBox(height: 32)],
                ...details,
              ],
            ),
    );
  }

  Widget _buildShare(ThemeData theme, bool hasSong) {
    return FilledButton.icon(
      onPressed: _openFilePicker,
      style: hasSong
          ? FilledButton.styleFrom(
              backgroundColor: theme.colorScheme.surfaceContainerHighest,
              foregroundColor: theme.colorScheme.onSurface,
            )
          : null,
      icon: const Icon(Icons.add_rounded),
      label: const Text('Share an MP3 File'),
    );
  }

  Widget _buildMembers(ThemeData theme, List<RoomUser> users, String? myId) {
    final playback = _roomService.playbackService;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text('Members', style: theme.textTheme.titleMedium),
            const SizedBox(width: 8),
            Text(
              '${users.length}',
              style: theme.textTheme.titleMedium
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
        ),
        const SizedBox(height: 4),
        if (playback == null)
          for (final user in users) _buildMember(theme, user, users, myId, null)
        else
          ListenableBuilder(
            listenable: playback,
            builder: (context, _) {
              final state = playback.state;
              return Column(
                children: [
                  for (final user in users)
                    _buildMember(
                      theme,
                      user,
                      users,
                      myId,
                      state.trackHash == null
                          ? null
                          : state.ready[user.id] ?? false,
                    ),
                ],
              );
            },
          ),
      ],
    );
  }

  /// One member. [ready] says whether their phone has the current song, or is
  /// null when nothing is loaded.
  Widget _buildMember(ThemeData theme, RoomUser user, List<RoomUser> users,
      String? myId, bool? ready) {
    final colors = theme.colorScheme;
    final label = memberLabel(user, users, myId);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          CircleAvatar(
            radius: 18,
            backgroundColor: colors.surfaceContainerHighest,
            foregroundColor: colors.onSurface,
            child: Icon(
              user.isHost ? Icons.wifi_tethering_rounded : Icons.smartphone_rounded,
              size: 18,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyLarge),
          ),
          if (user.isHost && label != 'Host')
            Text(
              'Host',
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: colors.onSurfaceVariant),
            ),
          if (ready != null) ...[
            const SizedBox(width: 12),
            if (ready)
              Icon(Icons.check_circle_rounded,
                  size: 20, color: colors.primary, semanticLabel: 'Ready')
            else
              SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  semanticsLabel: 'Getting the song',
                ),
              ),
          ],
        ],
      ),
    );
  }
}
