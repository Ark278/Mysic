import 'dart:async';

import 'package:flutter/material.dart';

import '../models/file_metadata.dart';
import '../player/playback_service.dart';
import '../player/playback_state.dart';
import '../services/file_transfer_service.dart';
import '../sync/offset_store.dart';
import 'offset_controls.dart';

/// Formats milliseconds as `m:ss`.
String formatPlaybackTime(int ms) {
  final totalSeconds = (ms < 0 ? 0 : ms) ~/ 1000;
  final minutes = totalSeconds ~/ 60;
  final seconds = totalSeconds % 60;
  return '$minutes:${seconds.toString().padLeft(2, '0')}';
}

/// Room player card: track, play/pause, seek bar, ready count, the ±10 ms
/// sync offset and sync diagnostics. Only the host can control playback;
/// everyone sees the same position.
class PlayerPanel extends StatefulWidget {
  const PlayerPanel({
    super.key,
    required this.playback,
    this.files,
    this.loadOffsetStore,
    this.tickInterval = const Duration(milliseconds: 200),
  });

  /// The room's synchronized player.
  final PlaybackService playback;

  /// Source of the "Play shared file" track (latest shared/received file).
  final FileTransferService? files;

  /// Loads the device's offset store when [playback] has none attached yet.
  final Future<OffsetStore> Function()? loadOffsetStore;

  /// How often the position refreshes while playing.
  final Duration tickInterval;

  @override
  State<PlayerPanel> createState() => _PlayerPanelState();
}

class _PlayerPanelState extends State<PlayerPanel> {
  Timer? _ticker;
  double? _dragValue;
  OffsetStore? _store;

  @override
  void initState() {
    super.initState();
    _subscribe(widget);
    _initStore();
  }

  @override
  void didUpdateWidget(PlayerPanel old) {
    super.didUpdateWidget(old);
    if (!identical(old.playback, widget.playback) ||
        !identical(old.files, widget.files)) {
      _unsubscribe(old);
      _subscribe(widget);
      _dragValue = null;
      _initStore();
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _unsubscribe(widget);
    super.dispose();
  }

  void _subscribe(PlayerPanel w) {
    w.playback.addListener(_onChanged);
    w.files?.addListener(_onChanged);
    _syncTicker();
  }

  void _unsubscribe(PlayerPanel w) {
    w.playback.removeListener(_onChanged);
    w.files?.removeListener(_onChanged);
  }

  Future<void> _initStore() async {
    final playback = widget.playback;
    _store = playback.offsetStore;
    if (_store != null) return;
    final loader = widget.loadOffsetStore;
    if (loader == null) return;
    final store = await loader();
    if (!mounted || !identical(playback, widget.playback)) return;
    playback.attachOffsetStore(store);
    setState(() => _store = store);
  }

  void _onChanged() {
    if (!mounted) return;
    _syncTicker();
    setState(() => _store ??= widget.playback.offsetStore);
  }

  void _syncTicker() {
    final playing = widget.playback.state.isPlaying;
    if (playing && _ticker == null) {
      _ticker = Timer.periodic(widget.tickInterval, (_) {
        if (mounted) setState(() {});
      });
    } else if (!playing) {
      _ticker?.cancel();
      _ticker = null;
    }
  }

  void _playShared(FileMetadata file) {
    final p = widget.playback;
    p.load(file.sha256Hash, fileName: file.fileName);
    p.play(0);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final p = widget.playback;
    final state = p.state;
    final canControl = p.canControl;
    final hasTrack = state.trackHash != null;
    final duration = p.durationMs ?? 0;
    final position = p.positionMs.clamp(0, duration > 0 ? duration : 0);
    final sliderValue = (_dragValue ?? position.toDouble())
        .clamp(0.0, duration > 0 ? duration.toDouble() : 0.0);
    final readyCount = state.ready.values.where((r) => r).length;
    final available = widget.files?.lastAvailableMetadata;

    return Card(
      elevation: 0,
      color: theme.colorScheme.secondaryContainer.withValues(alpha: 0.25),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(
          color: theme.colorScheme.secondary.withValues(alpha: 0.15),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(Icons.music_note_rounded,
                    size: 20, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    state.fileName ?? (hasTrack ? 'Unnamed track' : 'No track loaded'),
                    key: const Key('player_track_name'),
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                if (hasTrack)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.secondaryContainer,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      '$readyCount/${state.ready.length} ready',
                      key: const Key('player_ready_count'),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: theme.colorScheme.onSecondaryContainer,
                      ),
                    ),
                  ),
              ],
            ),
            if (canControl && available != null) ...[
              const SizedBox(height: 8),
              FilledButton.tonalIcon(
                key: const Key('player_play_shared'),
                onPressed: () => _playShared(available),
                icon: const Icon(Icons.queue_music_rounded),
                label: Text(
                  'Play shared file: ${available.fileName}',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
            Row(
              children: [
                IconButton.filled(
                  key: const Key('player_play_pause'),
                  tooltip: state.isPlaying ? 'Pause' : 'Play',
                  onPressed: canControl && hasTrack
                      ? (state.isPlaying ? p.pause : () => p.play())
                      : null,
                  icon: Icon(state.isPlaying
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded),
                ),
                Expanded(
                  child: Slider(
                    key: const Key('player_seek'),
                    value: sliderValue,
                    max: duration > 0 ? duration.toDouble() : 1,
                    onChanged: canControl && hasTrack && duration > 0
                        ? (v) => setState(() => _dragValue = v)
                        : null,
                    onChangeEnd: canControl && hasTrack && duration > 0
                        ? (v) {
                            setState(() => _dragValue = null);
                            p.seek(v.round());
                          }
                        : null,
                  ),
                ),
              ],
            ),
            Row(
              children: [
                Text(
                  '${formatPlaybackTime(sliderValue.round())} / '
                  '${formatPlaybackTime(duration)}',
                  key: const Key('player_time'),
                  style: theme.textTheme.bodySmall,
                ),
                const Spacer(),
                if (state.status == PlaybackStatus.preparing)
                  Text('Preparing…', style: theme.textTheme.bodySmall),
                if (!canControl)
                  Text(
                    'Host controls playback',
                    key: const Key('player_host_hint'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Text('Sync offset', style: theme.textTheme.labelLarge),
                const Spacer(),
                if (_store != null)
                  FittedBox(child: OffsetControls(store: _store!))
                else
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
              ],
            ),
            Theme(
              data: theme.copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                key: const Key('player_sync_details'),
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(bottom: 8),
                dense: true,
                title: Text('Sync details', style: theme.textTheme.labelLarge),
                children: [
                  _detail(theme, 'Clock offset',
                      '${p.syncedOffsetMs.toStringAsFixed(1)} ms'),
                  _detail(theme, 'RTT', p.rttMs == null ? '—' : '${p.rttMs} ms'),
                  _detail(
                      theme,
                      'Last drift error',
                      p.lastDriftErrorMs == null
                          ? '—'
                          : '${p.lastDriftErrorMs!.toStringAsFixed(1)} ms'),
                  _detail(theme, 'Start cost',
                      '${p.playStartCostMs.toStringAsFixed(1)} ms'),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _detail(ThemeData theme, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Text(label, style: theme.textTheme.bodySmall),
          const Spacer(),
          Text(value,
              style: theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace')),
        ],
      ),
    );
  }
}
