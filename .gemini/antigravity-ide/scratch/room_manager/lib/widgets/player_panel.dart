import 'dart:async';

import 'package:flutter/material.dart';

import '../player/playback_service.dart';
import '../player/playback_state.dart';
import '../player/playlist_service.dart';
import '../sync/offset_store.dart';
import '../theme.dart';
import 'names.dart';
import 'offset_controls.dart';

/// Formats milliseconds as `m:ss`.
String formatPlaybackTime(int ms) {
  final totalSeconds = (ms < 0 ? 0 : ms) ~/ 1000;
  final minutes = totalSeconds ~/ 60;
  final seconds = totalSeconds % 60;
  return '$minutes:${seconds.toString().padLeft(2, '0')}';
}

/// The room's player: the "stage" with the track, seek bar and play button,
/// and below it this device's ±10 ms sync offset. Only the host can control
/// playback; everyone sees the same position. Sync diagnostics are one tap
/// away, behind the info button.
class PlayerPanel extends StatefulWidget {
  const PlayerPanel({
    super.key,
    required this.playback,
    this.playlist,
    this.loadOffsetStore,
    this.tickInterval = const Duration(milliseconds: 200),
  });

  /// The room's synchronized player.
  final PlaybackService playback;

  /// The room's playlist, for the previous and next buttons.
  final PlaylistService? playlist;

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
        !identical(old.playlist, widget.playlist)) {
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
    w.playlist?.addListener(_onChanged);
    _syncTicker();
  }

  void _unsubscribe(PlayerPanel w) {
    w.playback.removeListener(_onChanged);
    w.playlist?.removeListener(_onChanged);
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

  void _showSyncDetails() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => _SyncDetails(playback: widget.playback),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _buildStage(context),
        const SizedBox(height: 20),
        _buildOffset(context),
      ],
    );
  }

  Widget _buildStage(BuildContext context) {
    final stage = StageColors.of(context);
    final text = Theme.of(context).textTheme;
    final state = widget.playback.state;
    final hasTrack = state.trackHash != null;
    final fileName = state.fileName;

    return Material(
      color: stage.background,
      borderRadius: BorderRadius.circular(28),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 24, 24, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              fileName != null
                  ? songTitle(fileName)
                  : hasTrack
                      ? 'Unnamed track'
                      : 'Nothing playing',
              key: const Key('player_track_name'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: text.headlineSmall?.copyWith(color: stage.foreground),
            ),
            const SizedBox(height: 4),
            if (hasTrack)
              ..._buildTransport(stage, text)
            else
              ..._buildIdle(stage, text),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildIdle(StageColors stage, TextTheme text) {
    final canControl = widget.playback.canControl;
    final playlist = widget.playlist;
    final first =
        playlist == null || playlist.items.isEmpty ? null : playlist.items.first;
    final canStart = canControl && first != null;
    final here = first != null && playlist!.isOnThisPhone(first);
    return [
      Text(
        !canControl
            ? 'The host picks the music.'
            : canStart
                ? here
                    ? 'Ready to play for the room.'
                    : 'Getting the first song.'
                : 'Share an MP3 to start the music.',
        style: text.bodyMedium?.copyWith(color: stage.muted),
      ),
      if (canStart) ...[
        const SizedBox(height: 20),
        FilledButton.icon(
          key: const Key('player_play_first'),
          onPressed: here ? () => playlist.play(first.sha256Hash) : null,
          style: FilledButton.styleFrom(
            backgroundColor: stage.control,
            foregroundColor: stage.onControl,
            disabledBackgroundColor: stage.track,
            disabledForegroundColor: stage.muted,
          ),
          icon: const Icon(Icons.play_arrow_rounded),
          label: Text(
            'Play ${songTitle(first.fileName)}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
      const SizedBox(height: 4),
    ];
  }

  List<Widget> _buildTransport(StageColors stage, TextTheme text) {
    final p = widget.playback;
    final state = p.state;
    final canControl = p.canControl;
    final duration = p.durationMs ?? 0;
    final position = p.positionMs.clamp(0, duration > 0 ? duration : 0);
    final sliderValue = (_dragValue ?? position.toDouble())
        .clamp(0.0, duration > 0 ? duration.toDouble() : 0.0);
    final canSeek = canControl && duration > 0;
    final playlist = widget.playlist;
    // The last reported position can be a little short of the duration. When a
    // song follows, it starts by itself, so this one is not shown as finished.
    final continues = state.isPlaying && (playlist?.hasNext ?? false);
    final atEnd = duration > 0 && position >= duration - 300 && !continues;
    final timeStyle = text.bodySmall?.copyWith(
      color: stage.muted,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

    return [
      Text(
        atEnd ? 'Finished' : _readyText(state),
        key: const Key('player_ready_count'),
        style: text.bodyMedium?.copyWith(color: stage.muted),
      ),
      const SizedBox(height: 12),
      SliderTheme(
        data: SliderThemeData(
          trackHeight: 4,
          activeTrackColor: stage.control,
          inactiveTrackColor: stage.track,
          thumbColor: stage.control,
          overlayColor: stage.control.withValues(alpha: 0.12),
          disabledActiveTrackColor: stage.control,
          disabledInactiveTrackColor: stage.track,
          disabledThumbColor: stage.control,
          // Without a thumb the bar reads as progress, not as a control.
          thumbShape: const RoundSliderThumbShape(
              enabledThumbRadius: 8, disabledThumbRadius: 0),
          trackShape: const _FullWidthTrackShape(),
        ),
        child: Slider(
          key: const Key('player_seek'),
          value: sliderValue,
          max: duration > 0 ? duration.toDouble() : 1,
          semanticFormatterCallback: (v) => formatPlaybackTime(v.round()),
          onChanged: canSeek ? (v) => setState(() => _dragValue = v) : null,
          onChangeEnd: canSeek
              ? (v) {
                  setState(() => _dragValue = null);
                  p.seek(v.round());
                }
              : null,
        ),
      ),
      Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(formatPlaybackTime(sliderValue.round()),
              key: const Key('player_time'), style: timeStyle),
          Text(formatPlaybackTime(duration),
              key: const Key('player_duration'), style: timeStyle),
        ],
      ),
      const SizedBox(height: 8),
      if (canControl)
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (playlist != null) ...[
              IconButton(
                key: const Key('player_previous'),
                tooltip: 'Previous song',
                onPressed: playlist.previous,
                color: stage.foreground,
                iconSize: 34,
                icon: const Icon(Icons.skip_previous_rounded),
              ),
              const SizedBox(width: 16),
            ],
            IconButton(
              key: const Key('player_play_pause'),
              tooltip: atEnd
                  ? 'Play again'
                  : state.isPlaying
                      ? 'Pause'
                      : 'Play',
              onPressed: atEnd
                  ? () => p.play(0)
                  : state.isPlaying
                      ? p.pause
                      : () => p.play(),
              style: IconButton.styleFrom(
                backgroundColor: stage.control,
                foregroundColor: stage.onControl,
                fixedSize: const Size.square(68),
              ),
              iconSize: 38,
              icon: Icon(atEnd
                  ? Icons.replay_rounded
                  : state.isPlaying
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded),
            ),
            if (playlist != null) ...[
              const SizedBox(width: 16),
              IconButton(
                key: const Key('player_next'),
                tooltip: 'Next song',
                onPressed: playlist.hasNext ? playlist.next : null,
                color: stage.foreground,
                disabledColor: stage.track,
                iconSize: 34,
                icon: const Icon(Icons.skip_next_rounded),
              ),
            ],
          ],
        )
      else
        Text(
          'Host controls playback',
          key: const Key('player_host_hint'),
          textAlign: TextAlign.center,
          style: text.bodyMedium?.copyWith(color: stage.muted),
        ),
    ];
  }

  String _readyText(PlaybackState state) {
    final total = state.ready.length;
    final ready = state.ready.values.where((r) => r).length;
    final phones = total == 1 ? 'phone' : 'phones';
    if (ready < total) return '$ready of $total $phones ready';
    return state.isPlaying ? 'Playing on $total $phones' : 'Ready on $total $phones';
  }

  Widget _buildOffset(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Sync offset', style: theme.textTheme.titleMedium),
                  Text(
                    'Hear an echo? Nudge this phone.',
                    style: theme.textTheme.bodyMedium?.copyWith(color: muted),
                  ),
                ],
              ),
            ),
            IconButton(
              key: const Key('player_sync_details'),
              tooltip: 'Sync details',
              alignment: Alignment.centerRight,
              padding: EdgeInsets.zero,
              color: muted,
              icon: const Icon(Icons.info_outline_rounded),
              onPressed: _showSyncDetails,
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (_store != null)
          OffsetControls(store: _store!)
        else
          const SizedBox(
            height: 48,
            child: Center(
              child: SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          ),
      ],
    );
  }
}

/// Seek bar track that spans the full width, lined up with the text around it.
class _FullWidthTrackShape extends RoundedRectSliderTrackShape {
  const _FullWidthTrackShape();

  @override
  Rect getPreferredRect({
    required RenderBox parentBox,
    Offset offset = Offset.zero,
    required SliderThemeData sliderTheme,
    bool isEnabled = false,
    bool isDiscrete = false,
  }) {
    final height = sliderTheme.trackHeight ?? 4;
    return Rect.fromLTWH(
      offset.dx,
      offset.dy + (parentBox.size.height - height) / 2,
      parentBox.size.width,
      height,
    );
  }
}

/// Bottom sheet: how the offset works, and live sync measurements.
class _SyncDetails extends StatelessWidget {
  const _SyncDetails({required this.playback});

  final PlaybackService playback;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
        child: ListenableBuilder(
          listenable: playback,
          builder: (context, _) {
            final drift = playback.lastDriftErrorMs;
            final rtt = playback.rttMs;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Sync details', style: theme.textTheme.titleLarge),
                const SizedBox(height: 8),
                Text(
                  'If this phone is ahead of the others, tap +10 ms to delay it. '
                  'If it is behind, tap −10 ms. Other phones are not affected.',
                  style: theme.textTheme.bodyMedium
                      ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
                const SizedBox(height: 16),
                _row(theme, 'Clock offset',
                    '${playback.syncedOffsetMs.toStringAsFixed(1)} ms'),
                _row(theme, 'Network round trip', rtt == null ? '—' : '$rtt ms'),
                _row(theme, 'Last drift error',
                    drift == null ? '—' : '${drift.toStringAsFixed(1)} ms'),
                _row(theme, 'Start delay',
                    '${playback.playStartCostMs.toStringAsFixed(1)} ms'),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _row(ThemeData theme, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(child: Text(label, style: theme.textTheme.bodyMedium)),
          Text(
            value,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w600,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}
