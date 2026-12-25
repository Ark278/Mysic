import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../widgets/room_state_provider.dart';
import '../widgets/page_layout.dart';
import 'room_screen.dart';

class CreateRoomScreen extends StatefulWidget {
  const CreateRoomScreen({super.key});

  @override
  State<CreateRoomScreen> createState() => _CreateRoomScreenState();
}

class _CreateRoomScreenState extends State<CreateRoomScreen> {
  String? _generatedCode;
  bool _entering = false;
  final _nameController = TextEditingController();

  @override
  void initState() {
    super.initState();
    // createRoom() notifies listeners, so it must not run during build.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _generatedCode != null) return;
      final code = RoomStateProvider.of(context).createRoom();
      setState(() => _generatedCode = code);
    });
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  void _copyToClipboard() {
    final code = _generatedCode;
    if (code == null) return;
    Clipboard.setData(ClipboardData(text: code));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Room code $code copied'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Future<void> _enterRoom() async {
    if (_generatedCode == null || _entering) return;
    setState(() => _entering = true);

    final roomService = RoomStateProvider.of(context);
    final roomName = _nameController.text.trim();
    final finalRoomName = roomName.isNotEmpty ? roomName : 'Room $_generatedCode';
    roomService.setRoomName(finalRoomName);

    final userId = _generateUserId();
    try {
      await roomService.initHostRoomManager(
        port: 42069,
        userId: userId,
        userName: 'Host',
        roomCode: _generatedCode!,
      );
    } catch (e) {
      debugPrint('[CREATE ROOM] Could not start the room: $e');
      if (!mounted) return;
      setState(() => _entering = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text('Could not start the room. Wait a moment and try again.')),
      );
      return;
    }

    roomService.setCurrentRoom(_generatedCode!);

    if (!mounted) return;
    Navigator.pushReplacement(
      context,
      MaterialPageRoute(
        builder: (context) => const RoomScreen(),
      ),
    );
  }

  String _generateUserId() {
    final random = Random();
    return List.generate(8, (_) => random.nextInt(16).toRadixString(16)).join();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;

    return Scaffold(
      appBar: AppBar(title: const Text('Create Room')),
      body: PageLayout(
        action: FilledButton(
          onPressed: _generatedCode == null || _entering ? null : _enterRoom,
          child: Text(_entering ? 'Opening\u2026' : 'Enter Room'),
        ),
        children: [
          Text('Room name', style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
          TextField(
            controller: _nameController,
            decoration: const InputDecoration(
              hintText: 'e.g. Jazz Night',
              counterText: '',
            ),
            textCapitalization: TextCapitalization.words,
            textInputAction: TextInputAction.done,
            maxLength: 30,
          ),
          const SizedBox(height: 28),
          Text('Room code', style: theme.textTheme.titleMedium),
          Row(
            children: [
              Expanded(
                child: Text(
                  _generatedCode ?? '------',
                  style: theme.textTheme.headlineSmall?.copyWith(
                    letterSpacing: 3,
                    color: theme.colorScheme.primary,
                  ),
                ),
              ),
              IconButton(
                icon: const Icon(Icons.copy_rounded, size: 20),
                color: muted,
                tooltip: 'Copy Code',
                alignment: Alignment.centerRight,
                padding: EdgeInsets.zero,
                onPressed: _copyToClipboard,
              ),
            ],
          ),
          Text(
            'Phones on your Wi-Fi will see this name and code under Join Room.',
            style: theme.textTheme.bodyMedium?.copyWith(color: muted),
          ),
        ],
      ),
    );
  }
}
