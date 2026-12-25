import 'package:flutter/material.dart';

import '../sync/offset_store.dart';

/// Formats an offset like "+30 ms", "-20 ms" or "0 ms".
String formatOffset(int ms) {
  if (ms == 0) return '0 ms';
  return ms > 0 ? '+$ms ms' : '$ms ms';
}

/// −10 ms / current offset / +10 ms, bound to an [OffsetStore]. The current
/// offset has a reset button once it is not zero.
class OffsetControls extends StatelessWidget {
  final OffsetStore store;

  const OffsetControls({super.key, required this.store});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final stepStyle = OutlinedButton.styleFrom(
      foregroundColor: theme.colorScheme.onSurface,
      padding: const EdgeInsets.symmetric(horizontal: 14),
    );
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final ms = store.offsetMs;
        // The row cannot wrap; larger text would push it off a small phone.
        return MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.3,
          child: Row(
            children: [
              OutlinedButton(
                key: const Key('offset_minus'),
                style: stepStyle,
                onPressed: ms <= -OffsetStore.maxMs ? null : store.decrement,
                child: const Text('−10 ms'),
              ),
              // Same width as the reset button, so the offset stays centered.
              const SizedBox(width: 40),
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    formatOffset(ms),
                    key: const Key('offset_label'),
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
              Opacity(
                opacity: ms == 0 ? 0 : 1,
                child: SizedBox(
                  width: 40,
                  child: IconButton(
                    key: const Key('offset_reset'),
                    tooltip: 'Reset offset',
                    padding: EdgeInsets.zero,
                    icon: const Icon(Icons.restart_alt_rounded, size: 20),
                    onPressed: ms == 0 ? null : store.reset,
                  ),
                ),
              ),
              OutlinedButton(
                key: const Key('offset_plus'),
                style: stepStyle,
                onPressed: ms >= OffsetStore.maxMs ? null : store.increment,
                child: const Text('+10 ms'),
              ),
            ],
          ),
        );
      },
    );
  }
}
