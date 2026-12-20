import 'package:flutter/material.dart';

import '../sync/offset_store.dart';

/// Formats an offset like "+30 ms", "-20 ms" or "0 ms".
String formatOffset(int ms) {
  if (ms == 0) return '0 ms';
  return ms > 0 ? '+$ms ms' : '$ms ms';
}

/// −10 ms / label / +10 ms / reset row bound to an [OffsetStore].
class OffsetControls extends StatelessWidget {
  final OffsetStore store;

  const OffsetControls({super.key, required this.store});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final ms = store.offsetMs;
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            OutlinedButton(
              key: const Key('offset_minus'),
              onPressed: ms <= -OffsetStore.maxMs ? null : store.decrement,
              child: const Text('−10 ms'),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Text(
                formatOffset(ms),
                key: const Key('offset_label'),
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            OutlinedButton(
              key: const Key('offset_plus'),
              onPressed: ms >= OffsetStore.maxMs ? null : store.increment,
              child: const Text('+10 ms'),
            ),
            IconButton(
              key: const Key('offset_reset'),
              tooltip: 'Reset offset',
              icon: const Icon(Icons.restart_alt),
              onPressed: ms == 0 ? null : store.reset,
            ),
          ],
        );
      },
    );
  }
}
