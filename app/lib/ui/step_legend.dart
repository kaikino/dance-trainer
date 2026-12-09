import 'package:flutter/material.dart';

import '../ble/protocol.dart';
import 'style.dart';

/// The steps in the order a beginner meets them.
const _legendSteps = [
  StepClass.forward,
  StepClass.back,
  StepClass.sideOut,
  StepClass.sideIn,
  StepClass.forwardOut,
  StepClass.forwardIn,
  StepClass.backOut,
  StepClass.backIn,
  StepClass.cross,
  StepClass.crossBehind,
  StepClass.kick,
  StepClass.inPlace,
];

/// What a verdict colour means, one line each.
String _verdictHelp(Verdict v) => switch (v) {
      Verdict.correct => 'The right step, on the beat.',
      Verdict.wrongStep => 'A different step from the one on the chart.',
      Verdict.offBeat => 'The right step, but early or late.',
      Verdict.missed => 'No step was felt on that beat.',
      _ => '',
    };

/// A bottom sheet with every step's icon, name and one plain sentence, and
/// what the chart's colours mean. Built from the same icons and names as the chart.
Future<void> showStepLegend(BuildContext context) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      constraints: const BoxConstraints(maxWidth: 760),
      builder: (context) => const StepLegend(),
    );

class StepLegend extends StatelessWidget {
  const StepLegend({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    Widget badge(IconData? icon, Color bg, Color fg) => Container(
          width: 40,
          height: 40,
          margin: const EdgeInsets.only(right: Space.sm),
          decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
          child: icon == null ? null : Icon(icon, color: fg, size: 24),
        );
    Widget row({required List<Widget> leading, required String title, required String text}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: Space.sm),
          child: Row(
            children: [
              SizedBox(width: 96, child: Row(children: leading)), // two 40 px badges, 8 apart,
              const SizedBox(width: Space.sm),
              Expanded(
                child: Text.rich(
                  TextSpan(children: [
                    TextSpan(text: '$title  ', style: const TextStyle(fontWeight: AppType.heavy)),
                    TextSpan(text: text, style: TextStyle(color: scheme.onSurfaceVariant)),
                  ]),
                  style: theme.textTheme.titleMedium,
                ),
              ),
            ],
          ),
        );
    String cap(String s) => s[0].toUpperCase() + s.substring(1);
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.75,
      maxChildSize: 0.95,
      builder: (context, controller) => ListView(
        controller: controller,
        padding: const EdgeInsets.fromLTRB(Space.xl, 0, Space.xl, Space.xl),
        children: [
          Text('The steps', style: theme.textTheme.heading),
          const SizedBox(height: Space.xs),
          Text('Left foot, then right foot. Arrows point the way the foot moves, seen from behind you.',
              style: theme.textTheme.bodyLarge?.copyWith(color: scheme.onSurfaceVariant)),
          const SizedBox(height: Space.sm),
          Text.rich(
            TextSpan(children: [
              const TextSpan(text: 'Land on the beat.  ', style: TextStyle(fontWeight: AppType.heavy)),
              TextSpan(
                  text: 'Lift the foot as its step crosses the dashed lift line, and put it down as the step '
                      'reaches the solid land line. The beat is when the foot lands.',
                  style: TextStyle(color: scheme.onSurfaceVariant)),
            ]),
            style: theme.textTheme.bodyLarge,
          ),
          const SizedBox(height: Space.sm),
          for (final c in _legendSteps)
            row(
              leading: [
                for (final f in Role.values) badge(stepIcon(c, f), scheme.primary, scheme.onPrimary),
              ],
              title: cap(stepLabel(c)),
              text: stepHelp(c),
            ),
          // A touch is drawn as on the chart: smaller and outlined.
          row(
            leading: [
              for (final f in Role.values)
                Container(
                  width: 40,
                  height: 40,
                  margin: const EdgeInsets.only(right: Space.sm),
                  alignment: Alignment.center,
                  child: Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: scheme.primary, width: 4),
                    ),
                    child: Icon(stepIcon(StepClass.sideIn, f), color: scheme.primary, size: 18),
                  ),
                ),
            ],
            title: 'Touch',
            text: 'A small outlined step: put the foot down without putting your weight on it, '
                'then move the same foot again.',
          ),
          // A turn is drawn as on the chart: the turn arrow with a ring round it.
          row(
            leading: [
              for (final left in [true, false])
                Container(
                  width: 40,
                  height: 40,
                  margin: const EdgeInsets.only(right: Space.sm),
                  child: CustomPaint(
                    painter: _TurnBadge(left: left, fill: scheme.primary),
                    child: Center(child: Icon(turnIcon(left: left), color: scheme.onPrimary, size: 16)),
                  ),
                ),
            ],
            title: 'Turn left, turn right',
            text: 'A quarter turn to face a new wall. The ring goes the way you turn. '
                'Turn on the step, then the other foot turns with you on its next step.',
          ),
          const SectionHeader('Colours'),
          for (final v in scoredVerdicts)
            row(
              leading: [badge(v.icon, v.fill, Colors.white)],
              title: cap(v.label),
              text: _verdictHelp(v),
            ),
        ],
      ),
    );
  }
}

/// A turn as the chart draws it, legend-sized: the step's circle and the ring.
class _TurnBadge extends CustomPainter {
  _TurnBadge({required this.left, required this.fill});
  final bool left;
  final Color fill;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    canvas.drawCircle(c, 11, Paint()..color = fill);
    paintTurnRing(canvas, c, 15, left: left, color: fill, width: 2.5); // inside the 40 px slot
  }

  @override
  bool shouldRepaint(_TurnBadge old) => old.left != left || old.fill != fill;
}
