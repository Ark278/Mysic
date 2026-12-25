import 'package:flutter/material.dart';

import '../models/file_metadata.dart';
import '../models/room_user.dart';
import '../player/playback_service.dart';
import '../player/playlist_service.dart';
import '../services/download_manager.dart';
import '../services/file_transfer_service.dart';
import 'names.dart';
import 'receiver_list.dart';

/// The room's playlist, the same on every phone. The host taps a song to play
/// it, drags songs into another order and removes them. A song that is not on
/// this phone yet shows its download. Empty when there are no songs.
class PlaylistSection extends StatelessWidget {
  const PlaylistSection({
    super.key,
    required this.playlist,
    required this.playback,
    required this.files,
    required this.users,
    required this.myId,
  });

  final PlaylistService playlist;
  final PlaybackService playback;
  final FileTransferService files;
  final List<RoomUser> users;
  final String? myId;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([playlist, files]),
      builder: (context, _) {
        final songs = playlist.items;
        if (songs.isEmpty) return const SizedBox.shrink();
        final theme = Theme.of(context);
        return Padding(
          padding: const EdgeInsets.only(bottom: 28),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Text('Playlist', style: theme.textTheme.titleMedium),
                  const SizedBox(width: 8),
                  Text(
                    '${songs.length}',
                    style: theme.textTheme.titleMedium
                        ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              ReorderableListView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                buildDefaultDragHandles: false,
                itemCount: songs.length,
                onReorderItem: (from, to) =>
                    playlist.move(songs[from].sha256Hash, to),
                itemBuilder: (context, i) => _SongRow(
                  key: ValueKey(songs[i].sha256Hash),
                  index: i,
                  song: songs[i],
                  section: this,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

enum _SongAction { playNext, receivers, remove }

class _SongRow extends StatelessWidget {
  const _SongRow({
    super.key,
    required this.index,
    required this.song,
    required this.section,
  });

  final int index;
  final FileMetadata song;
  final PlaylistSection section;

  /// This phone's transfers of the song, newest last (empty if someone else
  /// shared it).
  List<String> get _myShares => [
        for (final s in section.files.activeShares)
          if (s.sha256Hash == song.sha256Hash) s.transferId,
      ];

  List<TransferResult> get _results {
    final byReceiver = <String, TransferResult>{};
    for (final id in _myShares) {
      for (final r in section.files.downloadManager.getTransferResults(id)) {
        byReceiver[r.receiverUserId] = r;
      }
    }
    return byReceiver.values.toList();
  }

  void _onAction(BuildContext context, _SongAction action) {
    switch (action) {
      case _SongAction.playNext:
        section.playlist.playNext(song.sha256Hash);
      case _SongAction.remove:
        section.playlist.remove(song.sha256Hash);
      case _SongAction.receivers:
        showModalBottomSheet<void>(
          context: context,
          showDragHandle: true,
          isScrollControlled: true,
          builder: (_) => _buildReceivers(),
        );
    }
  }

  Widget _buildReceivers() {
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
        child: ListenableBuilder(
          listenable: section.files,
          builder: (context, _) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Who has ${songTitle(song.fileName)}',
                  style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 8),
              ReceiverList(
                  results: _results, users: section.users, myId: section.myId),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final playlist = section.playlist;
    final files = section.files;
    final canControl = playlist.canControl;
    final here = playlist.isOnThisPhone(song);
    final current = playlist.currentHash == song.sha256Hash;
    final task = here ? null : files.downloadManager.getTask(song.transferId);
    final downloading = task?.status == DownloadStatus.downloading;
    final stopped = task?.status == DownloadStatus.failed ||
        task?.status == DownloadStatus.cancelled;
    final results = _results;
    final missed = results.where((r) => !r.success && !r.alreadyHas).length;

    final (String?, bool) status = here
        ? missed > 0
            ? ("Didn't reach $missed ${missed == 1 ? 'phone' : 'phones'}", true)
            : (null, false)
        : switch (task?.status) {
            DownloadStatus.downloading => (
                'Downloading, ${(task!.progress * 100).toStringAsFixed(0)}%',
                false
              ),
            DownloadStatus.failed => ('Download failed', true),
            DownloadStatus.cancelled => ('Download cancelled', false),
            _ => ('Waiting to download', false),
          };
    final (statusText, isError) = status;

    final actions = [
      if (canControl && !current && index != playlist.currentIndex + 1)
        const PopupMenuItem(
            value: _SongAction.playNext, child: Text('Play next')),
      if (results.isNotEmpty)
        const PopupMenuItem(
            value: _SongAction.receivers, child: Text('Who has it')),
      if (canControl)
        const PopupMenuItem(
            value: _SongAction.remove, child: Text('Remove from playlist')),
    ];

    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: canControl && here && !current
            ? () => playlist.play(song.sha256Hash)
            : null,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 52),
          child: Row(
            children: [
              SizedBox(
                width: 32,
                child: current
                    ? Align(
                        alignment: Alignment.centerLeft,
                        child: Icon(Icons.graphic_eq_rounded,
                            size: 22,
                            color: colors.primary,
                            semanticLabel: 'Current song'),
                      )
                    : Text(
                        '${index + 1}',
                        maxLines: 1,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: colors.onSurfaceVariant,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        songTitle(song.fileName),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyLarge?.copyWith(
                          color: current ? colors.primary : null,
                          fontWeight: current ? FontWeight.w600 : null,
                        ),
                      ),
                      if (downloading) ...[
                        const SizedBox(height: 6),
                        LinearProgressIndicator(value: task!.progress),
                        const SizedBox(height: 4),
                      ],
                      if (statusText != null)
                        Text(
                          statusText,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                              color: isError
                                  ? colors.error
                                  : colors.onSurfaceVariant),
                        ),
                    ],
                  ),
                ),
              ),
              if (downloading)
                IconButton(
                  icon: const Icon(Icons.close_rounded),
                  tooltip: 'Cancel download',
                  onPressed: () => files.cancelDownload(song.transferId),
                )
              else if (stopped)
                IconButton(
                  icon: const Icon(Icons.refresh_rounded),
                  tooltip: 'Retry download',
                  onPressed: () => files.retryDownload(song.transferId),
                ),
              if (actions.isNotEmpty)
                PopupMenuButton<_SongAction>(
                  tooltip: 'Options for ${songTitle(song.fileName)}',
                  icon: Icon(Icons.more_horiz_rounded,
                      color: colors.onSurfaceVariant),
                  onSelected: (a) => _onAction(context, a),
                  itemBuilder: (_) => actions,
                ),
              if (canControl)
                ReorderableDragStartListener(
                  index: index,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Icon(Icons.drag_handle_rounded,
                        color: colors.onSurfaceVariant,
                        semanticLabel: 'Drag to reorder'),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
