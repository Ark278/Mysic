import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme.dart';

/// Home screen artwork: the same song on three phones, one row each, all at
/// the same moment.
class InStepArt extends StatelessWidget {
  const InStepArt({super.key});

  @override
  Widget build(BuildContext context) {
    final stage = StageColors.of(context);
    return ExcludeSemantics(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(28),
        child: ColoredBox(
          color: stage.background,
          child: CustomPaint(
            size: const Size(double.infinity, 240),
            painter: _InStepPainter(stage),
          ),
        ),
      ),
    );
  }
}

class _InStepPainter extends CustomPainter {
  const _InStepPainter(this.colors);

  final StageColors colors;

  static const _rows = 3;
  static const _pitch = 9.0;
  static const _barWidth = 4.0;

  /// Bar height, 0..1: a slow swell with a faster beat on top.
  static double _level(int i) {
    final swell = 0.55 + 0.45 * math.sin(i * 0.33);
    final beat = 0.5 + 0.5 * math.sin(i * 1.9 + 0.6);
    return 0.14 + 0.86 * swell * (0.35 + 0.65 * beat);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final playhead = size.width * 0.62;
    final rowHeight = size.height / (_rows + 0.5);
    final played = Paint()
      ..color = colors.control
      ..strokeWidth = _barWidth
      ..strokeCap = StrokeCap.round;
    final ahead = Paint()
      ..color = colors.track
      ..strokeWidth = _barWidth
      ..strokeCap = StrokeCap.round;

    for (var row = 0; row < _rows; row++) {
      final y = rowHeight * (row + 0.75);
      for (var i = 0; i * _pitch < size.width + _pitch; i++) {
        final x = i * _pitch + _pitch / 2;
        final half = _level(i) * rowHeight * 0.36;
        canvas.drawLine(
            Offset(x, y - half), Offset(x, y + half), x < playhead ? played : ahead);
      }
    }
  }

  @override
  bool shouldRepaint(_InStepPainter old) => old.colors != colors;
}
