import 'package:flutter/material.dart';

import '../models/room_user.dart';
import '../services/download_manager.dart';
import '../services/file_transfer_service.dart';
import 'names.dart';

/// Every file sent to or from this device, one row each. Empty when there are
/// none. The parent rebuilds it when [files] changes.
class FilesSection extends StatelessWidget {
  const FilesSection({
    super.key,
    required this.files,
    required this.users,
    required this.myId,
  });

  final FileTransferService files;
  final List<RoomUser> users;
  final String? myId;

  @override
  Widget build(BuildContext context) {
    final downloads = files.downloadManager;
    final tasks = [
      ...downloads.activeTasks,
      ...downloads.stoppedTasks,
      ...downloads.completedTasks,
    ];
    final shares = files.activeShares;
    if (tasks.isEmpty && shares.isEmpty) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(top: 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Files', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 4),
          for (final task in tasks) _DownloadRow(task: task, files: files),
          for (final share in shares.reversed)
            _SharedRow(
              key: ValueKey(share.fileId),
              fileName: share.fileName,
              results: downloads.getTransferResults(share.fileId),
              users: users,
              myId: myId,
            ),
        ],
      ),
    );
  }
}

class _DownloadRow extends StatelessWidget {
  const _DownloadRow({required this.task, required this.files});

  final DownloadTask task;
  final FileTransferService files;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final active = task.status == DownloadStatus.downloading;
    final failed = task.status == DownloadStatus.failed;
    final canRetry =
        (failed || task.status == DownloadStatus.cancelled) &&
        files.receivedMetadata(task.fileId) != null;
    final status = switch (task.status) {
      DownloadStatus.pending => 'Waiting',
      DownloadStatus.downloading =>
        'Downloading, ${(task.progress * 100).toStringAsFixed(0)}%',
      DownloadStatus.completed => 'Saved on this phone',
      DownloadStatus.failed => task.error ?? 'Download failed',
      DownloadStatus.cancelled => 'Cancelled',
    };

    return _FileRow(
      icon: failed ? Icons.error_outline_rounded : Icons.south_rounded,
      iconColor: failed ? colors.error : null,
      name: task.fileName,
      status: status,
      statusColor: failed ? colors.error : null,
      progress: active ? task.progress : null,
      trailing: active
          ? IconButton(
              icon: const Icon(Icons.close_rounded),
              tooltip: 'Cancel download',
              onPressed: () => files.cancelDownload(task.fileId),
            )
          : canRetry
              ? IconButton(
                  icon: const Icon(Icons.refresh_rounded),
                  tooltip: 'Retry download',
                  onPressed: () => files.retryDownload(task.fileId),
                )
              : null,
    );
  }
}

/// A file shared from this device. Tapping it shows who has it.
class _SharedRow extends StatefulWidget {
  const _SharedRow({
    super.key,
    required this.fileName,
    required this.results,
    required this.users,
    required this.myId,
  });

  final String fileName;
  final List<TransferResult> results;
  final List<RoomUser> users;
  final String? myId;

  @override
  State<_SharedRow> createState() => _SharedRowState();
}

class _SharedRowState extends State<_SharedRow> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final results = widget.results;
    final received = results.where((r) => r.success || r.alreadyHas).length;
    final failed = results.length - received;
    final status = [
      if (results.isEmpty) 'Shared by you',
      if (received > 0) 'Sent to $received ${received == 1 ? 'phone' : 'phones'}',
      if (failed > 0) '$failed failed',
    ].join(', ');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _FileRow(
          icon: failed > 0 ? Icons.error_outline_rounded : Icons.north_rounded,
          iconColor: failed > 0 ? colors.error : null,
          name: widget.fileName,
          status: status,
          statusColor: failed > 0 ? colors.error : null,
          trailing: results.isEmpty
              ? null
              : IconButton(
                  alignment: Alignment.centerRight,
                  padding: EdgeInsets.zero,
                  tooltip: _expanded ? 'Hide who has it' : 'Show who has it',
                  icon: Icon(_expanded
                      ? Icons.expand_less_rounded
                      : Icons.expand_more_rounded),
                  onPressed: () => setState(() => _expanded = !_expanded),
                ),
        ),
        if (_expanded && results.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(left: 48, bottom: 8),
            child: ReceiverList(
                results: results, users: widget.users, myId: widget.myId),
          ),
      ],
    );
  }
}

/// Who received a shared file, and how it went.
class ReceiverList extends StatelessWidget {
  const ReceiverList({
    super.key,
    required this.results,
    required this.users,
    required this.myId,
  });

  final List<TransferResult> results;
  final List<RoomUser> users;
  final String? myId;

  String _name(TransferResult r) {
    for (final u in users) {
      if (u.id == r.receiverUserId) return memberLabel(u, users, myId);
    }
    return 'Someone who left';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Column(
      children: [
        for (final r in results)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(_name(r),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    r.alreadyHas
                        ? 'Already had it'
                        : r.success
                            ? 'Received'
                            : r.error ?? 'Failed',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.end,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: r.success || r.alreadyHas
                          ? colors.onSurfaceVariant
                          : colors.error,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _FileRow extends StatelessWidget {
  const _FileRow({
    required this.icon,
    required this.name,
    required this.status,
    this.iconColor,
    this.statusColor,
    this.progress,
    this.trailing,
  });

  final IconData icon;
  final String name;
  final String status;
  final Color? iconColor;
  final Color? statusColor;
  final double? progress;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          CircleAvatar(
            radius: 18,
            backgroundColor: colors.surfaceContainerHighest,
            foregroundColor: iconColor ?? colors.onSurface,
            child: Icon(icon, size: 18),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyLarge),
                if (progress != null) ...[
                  const SizedBox(height: 6),
                  LinearProgressIndicator(value: progress),
                  const SizedBox(height: 4),
                ],
                Text(
                  status,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium
                      ?.copyWith(color: statusColor ?? colors.onSurfaceVariant),
                ),
              ],
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}
