import 'dart:async';
import 'package:flutter/material.dart';
import '../services/room_service.dart';
import '../services/download_manager.dart';
import '../widgets/player_panel.dart';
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
  bool _transfersExpanded = false;
  bool _subscribed = false;
  bool _wasInRoom = false;
  bool _closing = false;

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
    _roomService.removeListener(_updateHostAdvertisement);
    _roomService.removeListener(_onRoomChanged);
    _roomService.fileTransferService.removeListener(_onTransferChanged);
  }

  @override
  void dispose() {
    if (_subscribed) _unsubscribe();
    _roomService.stopHostAdvertisement();
    _adStarted = false;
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
    Navigator.pop(context);
    messenger?.showSnackBar(
      SnackBar(
        content: Text(reason),
        behavior: SnackBarBehavior.floating,
      ),
    );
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
      _roomService.addListener(_updateHostAdvertisement);
    }
  }

  void _updateHostAdvertisement() {
    if (!_roomService.isHost) return;
    final room = _roomService.currentRoom;
    if (room == null) return;
    _roomService.updateHostAdvertisement(
      _roomService.roomManager?.users.length ?? 1,
    );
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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final room = _roomService.currentRoom;

    if (room == null) {
      return Scaffold(
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.error_outline, size: 48, color: Colors.red),
              const SizedBox(height: 16),
              const Text('Room session expired or invalid.'),
              const SizedBox(height: 16),
              ElevatedButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Back to Home'),
              ),
            ],
          ),
        ),
      );
    }

    final dm = _roomService.fileTransferService.downloadManager;
    final playback = _roomService.playbackService;

    return Scaffold(
      appBar: AppBar(
        title: Text(_roomService.roomName.isNotEmpty
            ? _roomService.roomName
            : 'Collaboration Room'),
        leading: IconButton(
          icon: const Icon(Icons.logout_rounded),
          tooltip: 'Leave Room',
          onPressed: _leaveRoom,
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.info_outline_rounded),
            onPressed: () {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text('Room Status: Active | Code: ${room.code}'),
                  behavior: SnackBarBehavior.floating,
                ),
              );
            },
          )
        ],
      ),
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              theme.colorScheme.surface,
              theme.colorScheme.surfaceContainerLowest,
            ],
          ),
        ),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Room Code Banner Card
                Card(
                  elevation: 0,
                  color: theme.colorScheme.primaryContainer.withValues(alpha: 0.25),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20),
                    side: BorderSide(
                      color: theme.colorScheme.primary.withValues(alpha: 0.15),
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 20.0, horizontal: 16.0),
                    child: Column(
                      children: [
                        Text(
                          'ACTIVE ROOM CODE',
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: theme.colorScheme.primary,
                            fontWeight: FontWeight.bold,
                            letterSpacing: 1.5,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          room.code,
                          style: theme.textTheme.headlineMedium?.copyWith(
                            fontFamily: 'monospace',
                            fontWeight: FontWeight.bold,
                            color: theme.colorScheme.onPrimaryContainer,
                            letterSpacing: 4.0,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 20),

                // Synchronized player
                if (playback != null) ...[
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: MediaQuery.of(context).size.height * 0.45,
                    ),
                    child: SingleChildScrollView(
                      child: PlayerPanel(
                        playback: playback,
                        files: _roomService.fileTransferService,
                        loadOffsetStore: _roomService.loadOffsetStore,
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),
                ],

                // Members Header
                Row(
                  children: [
                    Icon(
                      Icons.people_alt_rounded,
                      size: 20,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      'Members',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                        color: theme.colorScheme.onSurface,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.secondaryContainer,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        '${_roomService.roomManager?.users.length ?? room.members.length}',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          color: theme.colorScheme.onSecondaryContainer,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),

                // Members List
                Expanded(
                  child: _buildMembersList(theme),
                ),

                // Active downloads
                if (dm.tasks.isNotEmpty)
                  _buildDownloadSection(theme, dm),

                const SizedBox(height: 12),

                // Transfer dock (sent files)
                if (dm.allTransferResults.isNotEmpty)
                  _buildTransferDock(theme, dm),

                const SizedBox(height: 12),

                // Share file button
                FilledButton.tonalIcon(
                  onPressed: _openFilePicker,
                  icon: const Icon(Icons.upload_file_rounded),
                  label: const Text('Share an MP3 File'),
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                ),
                const SizedBox(height: 8),

                // Bottom leave button
                OutlinedButton.icon(
                  onPressed: _leaveRoom,
                  icon: const Icon(Icons.logout_rounded),
                  label: const Text('Leave Room'),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    foregroundColor: theme.colorScheme.error,
                    side: BorderSide(color: theme.colorScheme.error.withValues(alpha: 0.5)),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDownloadSection(ThemeData theme, DownloadManager dm) {
    final tasks = [...dm.activeTasks, ...dm.stoppedTasks, ...dm.completedTasks];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.download_rounded, size: 18, color: theme.colorScheme.primary),
            const SizedBox(width: 6),
            Text('Transfers',
                style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.bold)),
          ],
        ),
        const SizedBox(height: 8),
        ...tasks.map((task) => _buildDownloadTile(theme, task)),
        const SizedBox(height: 8),
      ],
    );
  }

  Widget _buildDownloadTile(ThemeData theme, DownloadTask task) {
    final isActive = task.status == DownloadStatus.downloading;
    final isDone = task.status == DownloadStatus.completed;
    final isFailed = task.status == DownloadStatus.failed;
    final isCancelled = task.status == DownloadStatus.cancelled;
    final files = _roomService.fileTransferService;

    Color statusColor;
    IconData statusIcon;
    String statusText;

    if (isDone) {
      statusColor = theme.colorScheme.primary;
      statusIcon = Icons.check_circle;
      final elapsed = task.elapsed;
      if (elapsed != null) {
        if (elapsed.inSeconds < 1) {
          statusText = 'Completed in ${elapsed.inMilliseconds}ms';
        } else if (elapsed.inSeconds < 60) {
          statusText = 'Completed in ${(elapsed.inMilliseconds / 1000).toStringAsFixed(1)}s';
        } else {
          statusText = 'Completed in ${elapsed.inMinutes}m ${elapsed.inSeconds % 60}s';
        }
      } else {
        statusText = 'Completed';
      }
    } else if (isFailed) {
      statusColor = theme.colorScheme.error;
      statusIcon = Icons.error;
      statusText = task.error ?? 'Failed';
    } else if (isCancelled) {
      statusColor = theme.colorScheme.onSurfaceVariant;
      statusIcon = Icons.cancel_outlined;
      statusText = 'Cancelled';
    } else {
      statusColor = theme.colorScheme.tertiary;
      statusIcon = Icons.hourglass_bottom;
      statusText = '${(task.progress * 100).toStringAsFixed(0)}%';
    }

    return Card(
      margin: const EdgeInsets.only(bottom: 6),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            Icon(statusIcon, color: statusColor, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(task.fileName,
                      style: theme.textTheme.bodyMedium,
                      overflow: TextOverflow.ellipsis),
                  if (isActive) ...[
                    const SizedBox(height: 4),
                    LinearProgressIndicator(value: task.progress),
                  ],
                  Text(statusText,
                      style: theme.textTheme.bodySmall?.copyWith(color: statusColor)),
                ],
              ),
            ),
            if (isActive)
              IconButton(
                icon: const Icon(Icons.close_rounded),
                tooltip: 'Cancel download',
                onPressed: () => files.cancelDownload(task.fileId),
              ),
            if ((isFailed || isCancelled) &&
                files.receivedMetadata(task.fileId) != null)
              IconButton(
                icon: const Icon(Icons.refresh_rounded),
                tooltip: 'Retry download',
                onPressed: () => files.retryDownload(task.fileId),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildTransferDock(ThemeData theme, DownloadManager dm) {
    final results = dm.allTransferResults;
    final successful = results.where((r) => r.success && !r.alreadyHas).length;
    final alreadyHas = results.where((r) => r.alreadyHas).length;
    final failed = results.where((r) => !r.success && !r.alreadyHas).length;
    final total = results.length;

    return Card(
      color: theme.colorScheme.primaryContainer.withValues(alpha: 0.3),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
            child: Row(
              children: [
                Icon(Icons.cloud_done_rounded,
                    size: 18, color: theme.colorScheme.primary),
                const SizedBox(width: 6),
                Text('Sent Files',
                    style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.bold)),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.secondaryContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text('$total',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: theme.colorScheme.onSecondaryContainer,
                      )),
                ),
                const Spacer(),
                if (successful > 0)
                  _countChip(Icons.check_circle, theme.colorScheme.primary, '$successful'),
                if (alreadyHas > 0)
                  _countChip(Icons.folder_copy_outlined, theme.colorScheme.tertiary, '$alreadyHas'),
                if (failed > 0)
                  _countChip(Icons.error, theme.colorScheme.error, '$failed'),
                const SizedBox(width: 4),
                IconButton(
                  icon: Icon(_transfersExpanded
                      ? Icons.expand_less
                      : Icons.expand_more),
                  onPressed: () =>
                      setState(() => _transfersExpanded = !_transfersExpanded),
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
          ),
          if (_transfersExpanded && results.isNotEmpty)
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(context).size.height * 0.5,
              ),
              child: Scrollbar(
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  itemCount: results.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final r = results[index];
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Row(
                        children: [
                          Icon(
                            r.alreadyHas
                                ? Icons.folder_copy_outlined
                                : r.success
                                    ? Icons.check_circle
                                    : Icons.error,
                            size: 18,
                            color: r.alreadyHas
                                ? theme.colorScheme.tertiary
                                : r.success
                                    ? theme.colorScheme.primary
                                    : theme.colorScheme.error,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(r.receiverName,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodyMedium),
                                Text(r.fileId,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                        color: theme.colorScheme.onSurfaceVariant)),
                              ],
                            ),
                          ),
                          Text(
                            r.alreadyHas
                                ? 'already had'
                                : r.success
                                    ? 'sent'
                                    : r.error ?? 'failed',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: r.alreadyHas
                                  ? theme.colorScheme.tertiary
                                  : r.success
                                      ? theme.colorScheme.primary
                                      : theme.colorScheme.error,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _countChip(IconData icon, Color color, String label) {
    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 2),
          Text(label,
              style: TextStyle(fontSize: 12, color: color, fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }

  Widget _buildMembersList(ThemeData theme) {
    final users = _roomService.roomManager?.users ?? [];
    if (users.isEmpty) return _buildEmptyState(theme);
    return ListView.builder(
      itemCount: users.length,
      itemBuilder: (context, index) {
        final user = users[index];
        final isHost = user.isHost;
        final isYou = _roomService.roomManager != null &&
            user.id == _roomService.roomManager!.userId;
        return Card(
          margin: const EdgeInsets.only(bottom: 8),
          child: ListTile(
            leading: CircleAvatar(
              backgroundColor: isHost
                  ? theme.colorScheme.primary
                  : theme.colorScheme.secondaryContainer,
              child: Text(
                user.name[0].toUpperCase(),
                style: TextStyle(
                  color: isHost
                      ? theme.colorScheme.onPrimary
                      : theme.colorScheme.onSecondaryContainer,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            title: Text(user.name),
            trailing: isHost || isYou
                ? Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: isHost
                          ? theme.colorScheme.primaryContainer
                          : theme.colorScheme.tertiaryContainer,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      isHost ? 'HOST' : 'YOU',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 1,
                        color: isHost
                            ? theme.colorScheme.onPrimaryContainer
                            : theme.colorScheme.onTertiaryContainer,
                      ),
                    ),
                  )
                : null,
          ),
        );
      },
    );
  }

  Widget _buildEmptyState(ThemeData theme) {
    return Center(
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.all(24.0),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.group_off_rounded,
                  size: 64,
                  color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.4),
                ),
              ),
              const SizedBox(height: 24),
              Text(
                'Waiting for members',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                  color: theme.colorScheme.onSurface,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'No one has joined this room yet. Share the code above so others can connect.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
