import 'dart:io';

import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';

import '../services/room_service.dart';
import '../widgets/room_state_provider.dart';

class FilePickerScreen extends StatefulWidget {
  const FilePickerScreen({super.key});

  @override
  State<FilePickerScreen> createState() => _FilePickerScreenState();
}

class _FilePickerScreenState extends State<FilePickerScreen> {
  late RoomService _roomService;
  File? _selectedFile;
  bool _picking = false;
  bool _sending = false;
  String? _transferFileId;
  bool _listening = false;
  int _totalReceivers = 0;
  bool _expanded = false;

  bool get _isTransferring =>
      _sending && _transferFileId != null && !_isTransferComplete;

  bool get _isTransferComplete {
    if (_transferFileId == null) return false;
    final ft = _roomService.fileTransferService;
    final completed = ft.downloadManager.successfulTransfers(_transferFileId!);
    final alreadyHas = ft.downloadManager.alreadyHasCount(_transferFileId!);
    final failed = ft.downloadManager.failedTransfers(_transferFileId!);
    return completed + alreadyHas + failed >= _totalReceivers;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final service = RoomStateProvider.of(context);
    if (_listening && identical(service, _roomService)) return;
    if (_listening) _roomService.fileTransferService.removeListener(_onTransferChanged);
    _roomService = service;
    _roomService.fileTransferService.addListener(_onTransferChanged);
    _listening = true;
  }

  @override
  void dispose() {
    if (_listening) _roomService.fileTransferService.removeListener(_onTransferChanged);
    super.dispose();
  }

  void _onTransferChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _pickFile() async {
    setState(() => _picking = true);
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['mp3'],
      );
      if (result != null && result.files.single.path != null) {
        setState(() {
          _selectedFile = File(result.files.single.path!);
        });
      }
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _confirmTransfer() async {
    if (_selectedFile == null) return;

    setState(() => _sending = true);

    try {
      final users = _roomService.roomManager?.users ?? [];
      _totalReceivers = users.isNotEmpty ? users.length - 1 : 1;
      final meta = await _roomService.shareFile(_selectedFile!);
      _transferFileId = meta.fileId;
      setState(() {});
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to share file: $e')),
        );
        setState(() => _sending = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ft = _roomService.fileTransferService;

    return Scaffold(
      appBar: AppBar(title: const Text('Share an MP3 File')),
      body: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Members count + reload
            Row(
              children: [
                Icon(Icons.people_alt_rounded,
                    size: 16, color: theme.colorScheme.primary),
                const SizedBox(width: 6),
                Text(
                  '${_roomService.roomManager?.users.length ?? 0} members',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const Spacer(),
                IconButton(
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  tooltip: 'Refresh members',
                  onPressed: () {
                    _roomService.roomManager?.refreshState();
                    setState(() {});
                  },
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 24, minHeight: 24, maxWidth: 32, maxHeight: 32,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Card(
              child: InkWell(
                onTap: (_picking || _sending) ? null : _pickFile,
                borderRadius: BorderRadius.circular(20),
                child: Container(
                  padding: const EdgeInsets.all(24),
                  child: _picking
                      ? const SizedBox(
                          height: 80,
                          child: Center(child: CircularProgressIndicator()),
                        )
                      : _selectedFile == null
                      ? Column(
                          children: [
                            Icon(Icons.audiotrack_rounded,
                                size: 48, color: theme.colorScheme.primary),
                            const SizedBox(height: 12),
                            Text('Tap to choose an MP3 file',
                                style: theme.textTheme.bodyLarge),
                          ],
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(Icons.audiotrack_rounded,
                                    color: theme.colorScheme.primary),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Text(
                                    _selectedFile!.uri.pathSegments.last,
                                    style: theme.textTheme.titleMedium,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Text(
                              _formatSize(_selectedFile!.lengthSync()),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 12),
                            TextButton.icon(
                              onPressed: _picking ? null : _pickFile,
                              icon: const Icon(Icons.folder_open_rounded, size: 18),
                              label: const Text('Choose a different file'),
                            ),
                          ],
                        ),
                ),
              ),
            ),
            const SizedBox(height: 16),
            if (_sending && _transferFileId == null)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16),
                child: LinearProgressIndicator(),
              ),
            if (_sending && _transferFileId != null) ...[
              _buildAggregateProgress(theme, ft),
              const SizedBox(height: 12),
              _buildTransferDock(theme, ft),
              const SizedBox(height: 16),
            ],
            const Spacer(),
            FilledButton.icon(
              onPressed: (_selectedFile == null || _picking || _isTransferring)
                  ? null
                  : _confirmTransfer,
              icon: const Icon(Icons.cloud_upload_rounded),
              label: Text(_isTransferring
                  ? 'Sending\u2026'
                  : _sending && _transferFileId != null
                      ? 'Send Another'
                      : 'Send to Room'),
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 16),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAggregateProgress(ThemeData theme, ft) {
    final fileId = _transferFileId!;
    final completed = ft.downloadManager.successfulTransfers(fileId) +
        ft.downloadManager.alreadyHasCount(fileId);
    final total = _totalReceivers;
    final progress = total > 0 ? completed / total : 0.0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.cloud_done_rounded,
                size: 18, color: theme.colorScheme.primary),
            const SizedBox(width: 6),
            Expanded(
              child: Text('Transferring to $completed / $total users',
                  style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant),
                  overflow: TextOverflow.ellipsis),
            ),
          ],
        ),
        const SizedBox(height: 8),
        LinearProgressIndicator(value: progress),
      ],
    );
  }

  Widget _buildTransferDock(ThemeData theme, ft) {
    final fileId = _transferFileId!;
    final results = ft.downloadManager.getTransferResults(fileId);
    final successful = ft.downloadManager.successfulTransfers(fileId);
    final alreadyHas = ft.downloadManager.alreadyHasCount(fileId);
    final failed = ft.downloadManager.failedTransfers(fileId);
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
                  icon: Icon(_expanded
                      ? Icons.expand_less
                      : Icons.expand_more),
                  onPressed: () =>
                      setState(() => _expanded = !_expanded),
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
          ),
          if (_expanded && results.isNotEmpty)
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
                            child: Text(r.receiverName,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyMedium),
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

  String _formatSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}
