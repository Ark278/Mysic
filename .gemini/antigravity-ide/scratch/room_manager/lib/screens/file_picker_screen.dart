import 'dart:io';

import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';

import '../models/room_user.dart';
import '../services/room_service.dart';
import '../widgets/page_layout.dart';
import '../widgets/receiver_list.dart';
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
          // A new file starts over; the last one is listed in the room.
          _sending = false;
          _transferFileId = null;
        });
      }
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _confirmTransfer() async {
    if (_selectedFile == null) return;

    setState(() {
      _sending = true;
      _transferFileId = null;
    });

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
    final downloads = _roomService.fileTransferService.downloadManager;
    final file = _selectedFile;
    final fileId = _transferFileId;
    final done = _sending && _isTransferComplete;
    final failed = fileId == null ? 0 : downloads.failedTransfers(fileId);

    final Widget action;
    if (done && failed == 0) {
      action = FilledButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Done'),
      );
    } else {
      action = FilledButton(
        onPressed: (file == null || _picking || (_sending && !done))
            ? null
            : _confirmTransfer,
        child: Text(done
            ? 'Send Again'
            : _sending
                ? 'Sending\u2026'
                : 'Send to Room'),
      );
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Share an MP3 File')),
      body: PageLayout(
        action: action,
        children: [
          if (file == null) _buildChooser() else _buildSelected(file),
          if (_sending) ...[const SizedBox(height: 28), _buildProgress()],
        ],
      ),
    );
  }

  Widget _buildChooser() {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(28),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: _picking ? null : _pickFile,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 56),
          child: Column(
            children: [
              if (_picking)
                const SizedBox.square(
                    dimension: 40, child: CircularProgressIndicator())
              else
                Icon(Icons.library_music_rounded,
                    size: 40, color: theme.colorScheme.primary),
              const SizedBox(height: 16),
              Text('Tap to choose an MP3 file',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleMedium),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSelected(File file) {
    final theme = Theme.of(context);
    final busy = _picking || (_sending && !_isTransferComplete);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          file.uri.pathSegments.last,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.headlineSmall,
        ),
        const SizedBox(height: 4),
        Text(
          _formatSize(file.lengthSync()),
          style: theme.textTheme.bodyMedium
              ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
        const SizedBox(height: 12),
        OutlinedButton(
          onPressed: busy ? null : _pickFile,
          child: const Text('Choose a different file'),
        ),
      ],
    );
  }

  Widget _buildProgress() {
    final fileId = _transferFileId;
    if (fileId == null) return const LinearProgressIndicator();

    final theme = Theme.of(context);
    if (_totalReceivers == 0) {
      return Text(
        'You are the only one here, so nothing was sent yet. '
        'The song is in the playlist, and phones that join later will get it.',
        style: theme.textTheme.bodyMedium
            ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
      );
    }

    final downloads = _roomService.fileTransferService.downloadManager;
    final received =
        downloads.successfulTransfers(fileId) + downloads.alreadyHasCount(fileId);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Sent to $received / $_totalReceivers users',
            style: theme.textTheme.titleMedium),
        const SizedBox(height: 12),
        LinearProgressIndicator(value: received / _totalReceivers),
        const SizedBox(height: 8),
        ReceiverList(
          results: downloads.getTransferResults(fileId),
          users: _roomService.roomManager?.users ?? const <RoomUser>[],
          myId: _roomService.roomManager?.userId,
        ),
      ],
    );
  }

  String _formatSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}
