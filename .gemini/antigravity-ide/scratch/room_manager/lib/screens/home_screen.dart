import 'dart:io';

import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';

import '../services/room_service.dart';
import '../theme.dart';
import '../widgets/in_step_art.dart';
import '../widgets/room_state_provider.dart';
import 'create_room_screen.dart';
import 'join_room_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  late RoomService _roomService;
  bool _listening = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final service = RoomStateProvider.of(context);
    if (_listening && identical(service, _roomService)) return;
    if (_listening) _roomService.fileTransferService.removeListener(_onChanged);
    _roomService = service;
    _roomService.fileTransferService.addListener(_onChanged);
    _listening = true;
  }

  @override
  void dispose() {
    if (_listening) _roomService.fileTransferService.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _pickStorageDirectory() async {
    try {
      final path = await FilePicker.platform.getDirectoryPath();
      if (path != null && mounted) {
        await Directory(path).create(recursive: true);
        _roomService.fileTransferService.customStoragePath = path;
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not pick directory: $e')),
        );
      }
    }
  }

  void _open(Widget screen) {
    Navigator.push(context, MaterialPageRoute<void>(builder: (_) => screen));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final storagePath = _roomService.fileTransferService.customStoragePath;

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: kContentWidth),
            child: CustomScrollView(
              slivers: [
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Padding(
                    padding: const EdgeInsets.all(kPagePadding),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const InStepArt(),
                        const SizedBox(height: 32),
                        Text('Mysic', style: theme.textTheme.displayMedium),
                        const SizedBox(height: 4),
                        Text(
                          'One song, every phone, in step.',
                          style: theme.textTheme.bodyLarge?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 32),
                        const Spacer(),
                        FilledButton(
                          onPressed: () => _open(const CreateRoomScreen()),
                          child: const Text('Create Room'),
                        ),
                        const SizedBox(height: 12),
                        FilledButton(
                          onPressed: () => _open(const JoinRoomScreen()),
                          style: FilledButton.styleFrom(
                            backgroundColor:
                                theme.colorScheme.surfaceContainerHighest,
                            foregroundColor: theme.colorScheme.onSurface,
                          ),
                          child: const Text('Join Room'),
                        ),
                        const SizedBox(height: 8),
                        TextButton.icon(
                          onPressed: _pickStorageDirectory,
                          style: TextButton.styleFrom(
                            foregroundColor: theme.colorScheme.onSurfaceVariant,
                          ),
                          icon: const Icon(Icons.folder_outlined, size: 18),
                          label: Text(
                            storagePath != null
                                ? 'Saves to: $storagePath'
                                : 'Tap to set save folder',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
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
}
