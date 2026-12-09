import 'dart:math';

import 'package:flutter/material.dart';

import 'tokens.dart';

/// One point of a progress line: a session's score (0..1) and what to say
/// about it when it is picked.
typedef ProgressPoint = ({double value, String label});

/// A score over sessions as one line, oldest on the left, evenly spaced (one
/// slot per session, so a busy week does not crowd out the rest). 0–100 %
/// with quiet grid lines at 0, 50 and 100. Tap or drag to pick a session:
/// its label shows above the plot and its dot is ringed; the latest is
/// picked to begin with.
class ProgressChart extends StatefulWidget {
  const ProgressChart({super.key, required this.points, this.height = 180, this.firstLabel, this.lastLabel});

  final List<ProgressPoint> points;
  final double height;

  /// Under the first and last points (dates, usually).
  final String? firstLabel, lastLabel;

  @override
  State<ProgressChart> createState() => _ProgressChartState();
}

class _ProgressChartState extends State<ProgressChart> {
  int? _picked;

  int get _shown => min(_picked ?? widget.points.length - 1, widget.points.length - 1);

  void _pick(Offset at, double width) {
    final n = widget.points.length;
    if (n == 0) return;
    final i = n == 1 ? 0 : ((at.dx - _ProgressPainter.padX) / (width - 2 * _ProgressPainter.padX) * (n - 1)).round();
    setState(() => _picked = i.clamp(0, n - 1));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final points = widget.points;
    if (points.isEmpty) return const SizedBox.shrink();
    final p = points[_shown];
    final caption = theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    return Semantics(
      label: 'Scores over time, oldest first: ${points.map((p) => '${(p.value * 100).round()}%').join(', ')}',
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // The picked session, in text inks; the line carries no numbers.
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text('${(p.value * 100).round()}%',
                  style: theme.textTheme.titleLarge?.copyWith(fontWeight: AppType.heavy)),
              const SizedBox(width: Space.sm),
              Expanded(
                child: Text(p.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
              ),
            ],
          ),
          const SizedBox(height: Space.sm),
          LayoutBuilder(
            builder: (context, c) => GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (d) => _pick(d.localPosition, c.maxWidth),
              onHorizontalDragUpdate: (d) => _pick(d.localPosition, c.maxWidth),
              child: CustomPaint(
                size: Size(c.maxWidth, widget.height),
                painter: _ProgressPainter(
                  values: [for (final p in points) p.value],
                  picked: _shown,
                  line: theme.colorScheme.primary,
                  grid: Stage.line,
                  surface: theme.colorScheme.surfaceContainer,
                  axisStyle: caption ?? const TextStyle(fontSize: 12),
                ),
              ),
            ),
          ),
          if (widget.firstLabel != null || widget.lastLabel != null) ...[
            const SizedBox(height: Space.xs),
            Padding(
              padding: const EdgeInsets.only(left: _ProgressPainter.axisW),
              child: Row(
                children: [
                  Text(points.length > 1 ? widget.firstLabel ?? '' : '', style: caption),
                  const Spacer(),
                  Text(widget.lastLabel ?? '', style: caption),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// A small line for a list row: the same encoding as [ProgressChart], no
/// axes, no picking.
class Sparkline extends StatelessWidget {
  const Sparkline({super.key, required this.values, this.width = 96, this.height = 32});
  final List<double> values;
  final double width, height;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ExcludeSemantics(
      child: CustomPaint(
        size: Size(width, height),
        painter: _ProgressPainter(
          values: values,
          line: theme.colorScheme.primary,
          grid: Stage.line,
          surface: theme.colorScheme.surfaceContainer,
          compact: true,
        ),
      ),
    );
  }
}

class _ProgressPainter extends CustomPainter {
  _ProgressPainter({
    required this.values,
    required this.line,
    required this.grid,
    required this.surface,
    this.picked,
    this.axisStyle,
    this.compact = false,
  });

  final List<double> values;
  final Color line, grid, surface;
  final int? picked;
  final TextStyle? axisStyle;
  final bool compact;

  /// Room for the axis labels on the left, and so the end dots are not cut.
  static const axisW = 36.0, padX = axisW + 8, padY = 8.0;

  @override
  void paint(Canvas canvas, Size size) {
    final left = compact ? 4.0 : padX, right = compact ? 4.0 : 8.0, pad = compact ? 4.0 : padY;
    final w = size.width - left - right, h = size.height - 2 * pad;
    double y(double v) => pad + h * (1 - v.clamp(0.0, 1.0));
    double x(int i) => values.length == 1 ? left + w / 2 : left + w * i / (values.length - 1);

    // Recessive grid: 0, 50 and 100 %, labelled on the left.
    final gridPaint = Paint()
      ..color = grid
      ..strokeWidth = 1;
    for (final v in compact ? const [0.0] : const [0.0, 0.5, 1.0]) {
      canvas.drawLine(Offset(compact ? 0 : axisW + 4, y(v)), Offset(size.width, y(v)), gridPaint);
      if (axisStyle case final style? when !compact) {
        final tp = TextPainter(
          text: TextSpan(text: '${(v * 100).round()}%', style: style),
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: axisW);
        tp.paint(canvas, Offset(axisW - tp.width, y(v) - tp.height / 2));
      }
    }
    if (values.isEmpty) return;

    // The line: 2 px, round joins.
    final path = Path()..moveTo(x(0), y(values[0]));
    for (var i = 1; i < values.length; i++) {
      path.lineTo(x(i), y(values[i]));
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = line
        ..strokeWidth = 2
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round,
    );

    // Dots (8 px) with a 2 px surface ring so they read over the line; the
    // picked one is ringed in the line colour. A sparkline marks only its end.
    final dot = Paint()..color = line;
    final ring = Paint()..color = surface;
    for (var i = 0; i < values.length; i++) {
      if (compact && i != values.length - 1) continue;
      final c = Offset(x(i), y(values[i]));
      final r = compact ? 3.0 : 4.0;
      canvas.drawCircle(c, r + 2, ring);
      canvas.drawCircle(c, r, dot);
      if (i == picked) {
        canvas.drawCircle(
            c,
            r + 5,
            Paint()
              ..color = line
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2);
      }
    }
  }

  @override
  bool shouldRepaint(_ProgressPainter old) =>
      old.picked != picked || old.line != line || !_same(old.values, values) || old.compact != compact;

  static bool _same(List<double> a, List<double> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
