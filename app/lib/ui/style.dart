import 'dart:math';

import 'package:flutter/material.dart';

import '../ble/protocol.dart';
import '../models/preset.dart';
import 'tokens.dart';

export 'tokens.dart';

/// Shared words, colours, icons and small widgets, so every screen names and
/// draws steps and verdicts the same way.

/// Short human name for a step class, as the dancer reads it ("side out", "tap").
/// With [foot], a diagonal reads as the way it goes on the floor ("forward
/// right"); without, by its out/in name ("forward out").
String stepLabel(StepClass c, [Role? foot]) {
  String diagonal(String fb, bool out) =>
      foot == null ? '$fb ${out ? 'out' : 'in'}' : '$fb ${(foot == Role.left) == out ? 'left' : 'right'}';
  return switch (c) {
    StepClass.forward => 'forward',
    StepClass.back => 'back',
    StepClass.sideOut => 'side out',
    StepClass.sideIn => 'side in',
    StepClass.forwardOut => diagonal('forward', true),
    StepClass.forwardIn => diagonal('forward', false),
    StepClass.backOut => diagonal('back', true),
    StepClass.backIn => diagonal('back', false),
    StepClass.cross => 'cross in front',
    StepClass.crossBehind => 'cross behind',
    StepClass.kick => 'kick',
    StepClass.inPlace => 'tap',
    StepClass.turnOut => foot == null ? 'turn out' : 'turn ${foot == Role.left ? 'left' : 'right'}',
    StepClass.turnIn => foot == null ? 'turn in' : 'turn ${foot == Role.left ? 'right' : 'left'}',
    StepClass.none => 'no step',
  };
}

/// One plain sentence per step, for the step legend.
String stepHelp(StepClass c) => switch (c) {
      StepClass.forward => 'Step this foot forward.',
      StepClass.back => 'Step this foot backward.',
      StepClass.sideOut => 'Step outwards to the side.',
      StepClass.sideIn => 'Bring this foot in beside the other one, without crossing.',
      StepClass.forwardOut =>
        'Step forward and outwards: forward left with the left foot, forward right with the right.',
      StepClass.forwardIn => 'Step forward and inwards: forward right with the left foot, forward left with the right.',
      StepClass.backOut => 'Step back and outwards: back left with the left foot, back right with the right.',
      StepClass.backIn => 'Step back and inwards: back right with the left foot, back left with the right.',
      StepClass.cross => 'Step this foot across in front of the other foot.',
      StepClass.crossBehind => 'Step this foot across behind the other foot.',
      StepClass.kick => 'Swing the foot forward off the floor.',
      StepClass.inPlace => 'Touch the floor where you stand, no travel.',
      StepClass.turnOut => 'Turn a quarter on this step, away from the other foot: left with the left foot.',
      StepClass.turnIn => 'Turn a quarter on this step, towards the other foot: right with the left foot.',
      StepClass.none => '',
    };

/// "Left" or "Right"; lower-case it in the middle of a sentence.
String footName(Role r) => r == Role.left ? 'Left' : 'Right';

/// "turn left" or "turn right" for a step on which the dancer turns
/// ([PresetStep.turnsLeft]), else null.
String? turnLabel(PresetStep s) => switch (s.turnsLeft) {
      true => 'turn left',
      false => 'turn right',
      null => null,
    };

/// The curved arrow for a turn, the way the dancer turns.
IconData turnIcon({required bool left}) => left ? Icons.turn_left_rounded : Icons.turn_right_rounded;

/// The ring that marks a turning step on the chart and in the legend: most
/// of a circle round the step at [radius], with an arrowhead, going the way
/// the dancer turns as seen from above (left = anticlockwise).
void paintTurnRing(Canvas canvas, Offset centre, double radius, {required bool left, required Color color, double width = 4}) {
  const start = -pi / 2, sweep = 1.4 * pi; // from 12 o'clock, leaving a gap before it
  final dir = left ? -1.0 : 1.0; // canvas angles run clockwise
  canvas.drawArc(
    Rect.fromCircle(center: centre, radius: radius),
    start,
    dir * sweep,
    false,
    Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round,
  );
  // The arrowhead at the end, pointing along the ring.
  final end = start + dir * sweep;
  final tip = centre + Offset(cos(end), sin(end)) * radius;
  final along = Offset(-sin(end), cos(end)) * dir; // direction of travel
  final across = Offset(cos(end), sin(end));
  final head = width * 2.4;
  canvas.drawPath(
    Path()
      ..moveTo(tip.dx + along.dx * head, tip.dy + along.dy * head)
      ..lineTo(tip.dx + across.dx * head * 0.8, tip.dy + across.dy * head * 0.8)
      ..lineTo(tip.dx - across.dx * head * 0.8, tip.dy - across.dy * head * 0.8)
      ..close(),
    Paint()..color = color,
  );
}

/// Where a node's calibration stands, from its Status. One rule everywhere:
/// no status yet, or old firmware that does not report it, is [unknown] and
/// is not treated as needing calibration.
enum CalState { unknown, calibrated, boardMoved, tiltOnly, notCalibrated }

CalState calStateOf(Status? st) => switch (st) {
      null || Status(calFlags: null) => CalState.unknown,
      Status(boardMoved: true) => CalState.boardMoved,
      Status(knowsForward: true) => CalState.calibrated,
      Status(calibrated: true) => CalState.tiltOnly,
      _ => CalState.notCalibrated,
    };

extension CalStateX on CalState {
  /// Directions would be judged wrong until the node is calibrated (again).
  bool get needsCalibration =>
      this == CalState.boardMoved || this == CalState.tiltOnly || this == CalState.notCalibrated;
}

/// The stance calibration measures, and the step classifier assumes.
const stanceInstruction = 'Stand with your feet parallel and under your hips, about one foot-width apart, '
    'weight on both feet. Keep still until you feel a buzz.';

/// Arrow for a step, as the dancer sees the chart (left lane = left foot).
/// Side steps point outward and closes point inward; a cross goes inward past
/// the other foot, so it is the inward arrow doubled (as a kick is a doubled
/// forward); a cross behind dips down (back) and then goes inward. Diagonals
/// point the way the foot goes, mirrored per foot like the side steps.
/// Material glyphs, not Unicode arrows, which Android draws as emoji.
IconData? stepIcon(StepClass c, Role foot) {
  final left = foot == Role.left;
  return switch (c) {
    StepClass.forward => Icons.arrow_upward_rounded,
    StepClass.back => Icons.arrow_downward_rounded,
    StepClass.sideOut => left ? Icons.arrow_back_rounded : Icons.arrow_forward_rounded,
    StepClass.sideIn => left ? Icons.arrow_forward_rounded : Icons.arrow_back_rounded,
    StepClass.forwardOut => left ? Icons.north_west_rounded : Icons.north_east_rounded,
    StepClass.forwardIn => left ? Icons.north_east_rounded : Icons.north_west_rounded,
    StepClass.backOut => left ? Icons.south_west_rounded : Icons.south_east_rounded,
    StepClass.backIn => left ? Icons.south_east_rounded : Icons.south_west_rounded,
    StepClass.cross => left ? Icons.keyboard_double_arrow_right_rounded : Icons.keyboard_double_arrow_left_rounded,
    StepClass.crossBehind => left ? Icons.subdirectory_arrow_right_rounded : Icons.subdirectory_arrow_left_rounded,
    StepClass.kick => Icons.keyboard_double_arrow_up_rounded,
    StepClass.inPlace => Icons.adjust_rounded,
    StepClass.turnOut => left ? Icons.turn_left_rounded : Icons.turn_right_rounded,
    StepClass.turnIn => left ? Icons.turn_right_rounded : Icons.turn_left_rounded,
    StepClass.none => null,
  };
}

/// Colour, name and icon for each verdict. Pending steps use the theme's
/// primary. These colours mean only how a step was judged: a score is drawn in
/// the theme's primary and a status (calibrated, reconnected) in [StatusColors].
///
/// Two colour roles, so each reads in light and dark themes:
/// - [fill]: a solid background under white text and icons (chart footprints,
///   pop labels). The same in both themes.
/// - [ink]: text and icons on the theme's own surfaces: deep shades on light,
///   light tints on dark, each at least 4.5:1 against the surface.
extension VerdictStyle on Verdict {
  Color get fill => switch (this) {
        Verdict.correct => const Color(0xFF2E7D32), // green 800
        Verdict.wrongStep => const Color(0xFFC62828), // red 800
        Verdict.offBeat => const Color(0xFFE65100), // orange 900: reads as amber, white text stays legible
        Verdict.missed => const Color(0xFF546E7A), // slate: apart from the indigo of pending steps and from "empty"
        Verdict.extra || Verdict.unjudged => const Color(0xFF757575),
      };

  Color inkFor(Brightness b) => b == Brightness.dark
      ? switch (this) {
          Verdict.correct => const Color(0xFF81C784),
          Verdict.wrongStep => const Color(0xFFEF9A9A),
          Verdict.offBeat => const Color(0xFFFFB74D),
          Verdict.missed => const Color(0xFFB0BEC5),
          Verdict.extra || Verdict.unjudged => const Color(0xFFBDBDBD),
        }
      : switch (this) {
          Verdict.correct => const Color(0xFF1B5E20),
          Verdict.wrongStep => const Color(0xFFB71C1C),
          Verdict.offBeat => const Color(0xFFB54708),
          Verdict.missed => const Color(0xFF455A64),
          Verdict.extra || Verdict.unjudged => const Color(0xFF616161),
        };

  Color ink(BuildContext context) => inkFor(Theme.of(context).brightness);

  /// Lower case, like every verdict label (chart pops, tallies, pills).
  String get label => switch (this) {
        Verdict.correct => 'correct',
        Verdict.wrongStep => 'wrong step',
        Verdict.offBeat => 'off beat',
        Verdict.missed => 'missed',
        Verdict.extra => 'extra',
        Verdict.unjudged => 'not judged',
      };

  /// The label after a count: "1 wrong step", "5 wrong steps", "3 missed".
  String labelFor(int n) => switch (this) {
        Verdict.wrongStep => n == 1 ? 'wrong step' : 'wrong steps',
        Verdict.extra => n == 1 ? 'extra step' : 'extra steps',
        _ => label,
      };

  /// "5 wrong steps".
  String counted(int n) => '$n ${labelFor(n)}';

  /// All filled, rounded glyphs.
  IconData get icon => switch (this) {
        Verdict.correct => Icons.check_circle_rounded,
        Verdict.wrongStep => Icons.cancel_rounded,
        Verdict.offBeat => Icons.watch_later_rounded,
        Verdict.missed => Icons.do_not_disturb_on_rounded,
        Verdict.extra || Verdict.unjudged => Icons.help_rounded,
      };
}

/// The verdicts a dancer is scored on, in display order.
const scoredVerdicts = [Verdict.correct, Verdict.wrongStep, Verdict.offBeat, Verdict.missed];

/// The longest scored-verdict label after a count, to size a row of tiles by.
final widestVerdictLabel = scoredVerdicts.map((v) => v.labelFor(2)).reduce((a, b) => a.length >= b.length ? a : b);

/// [child], laid out at least as large as [sizer] (drawn invisibly). In a
/// row of equal tiles, each FittedBox then scales its content by the same
/// factor, so a short label is not drawn bigger than a long one.
class SizedLike extends StatelessWidget {
  const SizedLike({super.key, required this.sizer, required this.child, this.alignment = Alignment.center});
  final Widget sizer, child;
  final AlignmentGeometry alignment;

  @override
  Widget build(BuildContext context) => Stack(
        alignment: alignment,
        children: [ExcludeSemantics(child: Visibility.maintain(visible: false, child: sizer)), child],
      );
}

/// Black or white, whichever reads on [background] (icons on filled circles).
Color onColor(Color background) => background.computeLuminance() > 0.4 ? Colors.black87 : Colors.white;

/// A column that fills the screen when it fits and scrolls when it does not
/// (phone landscape, large text). [Spacer]s in [child] share the spare height.
/// [child] is measured by its intrinsic height, so it must not contain a
/// LayoutBuilder.
class FillScrollView extends StatelessWidget {
  const FillScrollView({super.key, required this.child, this.padding = EdgeInsets.zero});
  final Widget child;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, c) => SingleChildScrollView(
          padding: padding,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: max(0, c.maxHeight - padding.vertical)),
            child: IntrinsicHeight(child: child),
          ),
        ),
      );
}

/// Centres content and keeps it at a readable width on a tablet.
class ContentWidth extends StatelessWidget {
  const ContentWidth({super.key, required this.child, this.maxWidth = Space.column});
  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, c) => Align(
          alignment: Alignment.topCenter,
          heightFactor: 1,
          child: SizedBox(width: min(maxWidth, c.maxWidth), child: child),
        ),
      );
}

/// Section heading used on every list screen.
class SectionHeader extends StatelessWidget {
  const SectionHeader(this.text, {super.key, this.trailing, this.top = Space.xl});
  final String text;
  final Widget? trailing;
  final double top;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(Space.xs, top, Space.xs, Space.sm),
      child: Row(
        children: [
          Expanded(
            child: Text(text.toUpperCase(),
                style: theme.textTheme.overline.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          ),
          if (trailing != null) trailing!,
        ],
      ),
    );
  }
}

/// A bar of buttons pinned to the bottom of a screen. The first button is the
/// main one and gets the most room. With [stackOnPhone], a phone gets the
/// buttons one above the other at full width instead (for long labels).
class BottomActions extends StatelessWidget {
  const BottomActions({super.key, required this.children, this.maxWidth = Space.column, this.stackOnPhone = false});
  final List<Widget> children;
  final double maxWidth;
  final bool stackOnPhone;

  @override
  Widget build(BuildContext context) {
    final phone = !Space.isTablet(context);
    final stack = stackOnPhone && phone;
    // Three or more on a phone: the main button on its own row, the rest
    // shared below, so no label has to wrap.
    final split = phone && !stack && children.length >= 3;
    Widget row(List<Widget> buttons, {bool weighted = true}) => Row(
          children: [
            for (var i = 0; i < buttons.length; i++) ...[
              if (i > 0) const SizedBox(width: Space.md),
              Expanded(flex: weighted && i == 0 ? 2 : 1, child: SizedBox(height: Sizes.button, child: buttons[i])),
            ],
          ],
        );
    // A darker bar with a hairline along its top.
    return Material(
      color: Stage.night,
      shape: const Border(top: BorderSide(color: Stage.line)),
      child: ContentWidth(
        maxWidth: maxWidth,
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: Space.gutter(context), vertical: Space.md),
          child: stack
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < children.length; i++) ...[
                      if (i > 0) const SizedBox(height: Space.sm),
                      SizedBox(height: Sizes.button, child: children[i]),
                    ],
                  ],
                )
              : split
                  ? Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SizedBox(height: Sizes.button, child: children.first),
                        const SizedBox(height: Space.sm),
                        row(children.sublist(1), weighted: false),
                      ],
                    )
                  : row(children),
        ),
      ),
    );
  }
}

/// A small non-interactive status pill: icon plus text, tinted.
class StatusPill extends StatelessWidget {
  const StatusPill({super.key, required this.icon, required this.text, this.color});
  final IconData icon;
  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = color ?? Theme.of(context).colorScheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Space.md, vertical: Space.xs),
      decoration: BoxDecoration(color: c.withValues(alpha: 0.12), borderRadius: Radii.smAll),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: c),
          const SizedBox(width: Space.xs),
          Flexible(
            child: Text(text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.label.copyWith(color: c)),
          ),
        ],
      ),
    );
  }
}

/// Accuracy as a thick ring in the theme's primary, with the percentage in
/// the middle.
class ScoreRing extends StatelessWidget {
  const ScoreRing({super.key, required this.value, required this.caption, this.size = 180});
  final double? value;
  final String caption;
  final double size;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final v = value;
    final color = v == null ? theme.colorScheme.outline : theme.colorScheme.primary;
    return SizedBox.square(
      dimension: size,
      child: Stack(
        fit: StackFit.expand,
        children: [
          DecoratedBox(decoration: BoxDecoration(shape: BoxShape.circle, color: Theme.of(context).colorScheme.surface)),
          CircularProgressIndicator(
            value: v ?? 0,
            strokeWidth: size * 0.075,
            strokeCap: StrokeCap.round,
            color: color,
            backgroundColor: color.withValues(alpha: 0.14),
          ),
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(v == null ? '–' : '${(v * 100).round()}%',
                    // Sized from the ring, not the type scale: it fills the middle.
                    style: theme.textTheme.display.copyWith(fontSize: size * 0.25, color: color, height: 1)),
                const SizedBox(height: Space.xs),
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: size * 0.15),
                  child: Text(caption,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A routine's first bars as two rows of small step icons (L over R), one
/// column per beat, so routines can be told apart at a glance.
class StepPatternPreview extends StatelessWidget {
  const StepPatternPreview({super.key, required this.preset, this.bars = 2, this.color, this.footLabels = true});
  final Preset preset;
  final int bars;
  final Color? color;

  /// An "L" and "R" in front of the rows.
  final bool footLabels;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final c = color ?? scheme.primary;
    Widget cell(Role foot, int beat) {
      final s = preset.steps.where((s) => s.foot == foot && s.beat.floor() == beat).firstOrNull;
      final icon = s == null ? null : stepIcon(s.stepClass, foot);
      return Expanded(
        child: AspectRatio(
          aspectRatio: 1,
          child: Container(
            margin: const EdgeInsets.all(2),
            decoration: BoxDecoration(
              color: icon == null ? scheme.outlineVariant.withValues(alpha: 0.35) : c,
              shape: BoxShape.circle,
            ),
            child: icon == null
                ? null
                : FittedBox(child: Padding(padding: const EdgeInsets.all(4), child: Icon(icon, color: onColor(c)))),
          ),
        ),
      );
    }

    final labelStyle = Theme.of(context)
        .textTheme
        .label
        .copyWith(fontWeight: AppType.heavy, color: scheme.onSurfaceVariant, height: 1);
    return Semantics(
      label: 'First $bars bars, left foot over right foot',
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final foot in Role.values)
            Row(children: [
              if (footLabels)
                SizedBox(
                  width: 18,
                  child: Text(foot == Role.left ? 'L' : 'R', style: labelStyle, textAlign: TextAlign.center),
                ),
              for (var b = 1; b <= bars * preset.beatsPerBar; b++) cell(foot, b),
            ]),
        ],
      ),
    );
  }
}
