import 'dart:math';
import 'dart:ui' show Offset, Rect;

import '../ble/protocol.dart';
import '../models/preset.dart';

/// Where each foot stands on the floor over a routine, worked out from the
/// step classes alone (not from the sensors): a static reference for the
/// floor map. Metres, seen from behind the dancer: +x is the dancer's right,
/// +y is forward. Out/in are relative to the midline, as in the step classes.
class FloorPlan {
  FloorPlan(this.preset) {
    final pos = {Role.left: const Offset(-gap / 2, 0), Role.right: const Offset(gap / 2, 0)};
    start = Map.of(pos);
    final lastBeat = {Role.left: double.negativeInfinity, Role.right: double.negativeInfinity};
    // The way the dancer faces (radians, anticlockwise from the front) and each
    // foot's own heading: a step is worked out in the dancer's frame and turned
    // onto the floor; after a turning step the dancer faces the new wall, and
    // each foot turns to it when it next moves.
    var facing = 0.0;
    final heading = {Role.left: 0.0, Role.right: 0.0};
    for (final i in preset.beatOrder) {
      final s = preset.steps[i];
      final from = pos[s.foot]!;
      final fromB = rotate(from, -facing);
      final otherB = rotate(pos[_other(s.foot)]!, -facing);
      // A foot that has yet to turn to the way the dancer now faces comes round
      // on this step: it squares up beside the foot that turned and steps from
      // there (the Electric Slide's 17: the right foot swings round the left,
      // which turned on 16, straight into the grapevine's first side step).
      final catchingUp = (heading[s.foot]! - facing).abs() > 1e-9;
      final baseB = catchingUp ? besideOther(s.foot, otherB) : fromB;
      // A touch (no weight) lands beside the other foot, whichever way it came
      // from: the close in a grapevine, the touch after the Electric Slide's
      // walk back.
      final toB = s.weight ? landing(s.stepClass, s.foot, baseB, otherB) : besideOther(s.foot, otherB);
      final to = rotate(toB, facing);
      final turned = facing - s.turnDeg * pi / 180;   // "turn" < 0 = left = anticlockwise
      // The swing ends on the beat (the landing is the beat); it starts
      // [liftBeats] before, at the chart's lift line, never before the same
      // foot's previous landing.
      final room = s.beat - lastBeat[s.foot]!;
      final dur = min(liftBeats, max(0.25, room * 0.75));
      final m = FloorMove(i, s.foot, s.stepClass, s.beat, dur, from, to,
          frame: facing, fromB: fromB, toB: toB, headFrom: heading[s.foot]!, headTo: turned);
      moves.add(m);
      _byFoot[s.foot]!.add(m);
      pos[s.foot] = to;
      lastBeat[s.foot] = s.beat;
      heading[s.foot] = turned;
      facing = turned;
    }
  }

  /// Where a touch by [foot] lands: beside the other foot, on its own side.
  static Offset besideOther(Role foot, Offset other) =>
      Offset(other.dx + (foot == Role.left ? -1.0 : 1.0) * gap, other.dy);

  /// [p] turned [a] radians anticlockwise about the floor's origin.
  static Offset rotate(Offset p, double a) =>
      a == 0 ? p : Offset(p.dx * cos(a) - p.dy * sin(a), p.dx * sin(a) + p.dy * cos(a));

  final Preset preset;
  late final Map<Role, Offset> start;
  final moves = <FloorMove>[];
  final _byFoot = {Role.left: <FloorMove>[], Role.right: <FloorMove>[]};

  /// Beats before the landing at which a step's swing starts: the step
  /// chart's dashed lift line, and when the floor map lifts the foot.
  static const liftBeats = 0.75;

  /// Centre-to-centre distance of the feet side by side (almost together), a
  /// step's length, a side step.
  static const gap = 0.18, stride = 0.36, side = 0.40;

  /// How far a cross lands past the other foot, and in front of or behind it:
  /// straight behind it, so the close that follows slides in sideways.
  static const crossPast = 0.0, crossDepth = 0.20;

  static Role _other(Role f) => f == Role.left ? Role.right : Role.left;

  /// Where a step of [cls] by [foot] from [from] lands, the other foot at [other].
  static Offset landing(StepClass cls, Role foot, Offset from, Offset other) {
    final o = foot == Role.left ? -1.0 : 1.0; // outward along x
    final beside = other.dx + o * gap; // closed up beside the other foot
    return switch (cls) {
      StepClass.forward => from.translate(0, stride),
      StepClass.back => from.translate(0, -stride),
      StepClass.sideOut => from.translate(o * side, 0),
      StepClass.sideIn => Offset(beside, other.dy),
      StepClass.forwardOut => from.translate(o * side, stride),
      StepClass.backOut => from.translate(o * side, -stride),
      StepClass.forwardIn => Offset(beside, from.dy + stride),
      StepClass.backIn => Offset(beside, from.dy - stride),
      StepClass.cross => Offset(other.dx - o * crossPast, other.dy + crossDepth),
      StepClass.crossBehind => Offset(other.dx - o * crossPast, other.dy - crossDepth),
      // A turn is scheduled for the node (PresetStep.nodeClass), never written in a preset.
      StepClass.inPlace || StepClass.kick || StepClass.none || StepClass.turnOut || StepClass.turnIn => from,
    };
  }

  /// One foot at [beat]: where it is, how high (0..1) and the move it is in.
  FootPose foot(Role f, double beat) {
    final list = _byFoot[f]!;
    // Last move starting at or before beat (binary search on landing beat).
    var lo = 0, hi = list.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (list[mid].beat - list[mid].dur <= beat) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    if (lo == 0) return FootPose(start[f]!, 0, null, null);
    final m = list[lo - 1];
    final t = (beat - (m.beat - m.dur)) / m.dur;
    if (t >= 1) return FootPose(m.to, 0, null, m, heading: m.headTo);
    final e = _ease(t);
    // In the dancer's frame for this step (forward = up), turned onto the floor at the end.
    var p = Offset.lerp(m.fromB, m.toB, e)!;
    if (m.cls == StepClass.sideIn) {
      // A close is a sideways move: any forward or back part (out of a cross)
      // is done early, then the foot slides in beside the other.
      p = Offset(p.dx, m.fromB.dy + (m.toB.dy - m.fromB.dy) * _ease(min(1.0, t / 0.45)));
    }
    var lift = sin(pi * t);
    if (m.cls == StepClass.kick) {
      p = p.translate(0, 0.30 * sin(pi * t));
      lift = 1.6 * lift;
    } else if (m.cls == StepClass.inPlace) {
      lift *= 0.55;
    } else if (m.cls == StepClass.crossBehind || m.cls == StepClass.cross) {
      // Swing round the standing foot rather than through it.
      final d = m.cls == StepClass.cross ? 1.0 : -1.0;
      p = p.translate(0, d * 0.12 * sin(pi * t));
    }
    return FootPose(rotate(p, m.frame), lift, m, lo >= 2 ? list[lo - 2] : null,
        progress: t, heading: m.headFrom + (m.headTo - m.headFrom) * e);
  }

  /// The floor the routine covers: every spot a foot lands on (metres).
  late final Rect extent = () {
    var r = Rect.fromPoints(start[Role.left]!, start[Role.right]!);
    for (final m in moves) {
      r = r.expandToInclude(Rect.fromCircle(center: m.to, radius: 0.001));
    }
    return r;
  }();

  /// The next [n] moves landing after [beat], in order.
  List<FloorMove> upcoming(double beat, int n) {
    var lo = 0, hi = moves.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (moves[mid].beat <= beat) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return moves.sublist(lo, min(moves.length, lo + n));
  }

  /// Moves that landed in the last [within] beats (for landing ripples).
  Iterable<FloorMove> landedWithin(double beat, double within) =>
      moves.where((m) => m.beat <= beat && beat - m.beat < within);

  /// Beats in one repetition of the pattern: the shortest whole number of bars
  /// after which the steps repeat, else the shortest whole number of beats (a
  /// loop that is not whole bars, such as two 17-count walls in 4/4). The
  /// whole routine if it never repeats.
  double get loopBeats {
    final steps = [for (final i in preset.beatOrder) preset.steps[i]];
    final bpb = preset.beatsPerBar.toDouble();
    for (final unit in [bpb, 1.0]) {
      for (var len = unit; len < preset.lastBeat; len += unit) {
        final first = steps.where((s) => s.beat < len + 1).toList();
        if (first.isEmpty || first.length >= steps.length) continue;
        // With turns the floor pattern repeats only once they add up to whole circles.
        if (first.fold<int>(0, (t, s) => t + s.turnDeg) % 360 != 0) continue;
        var same = true;
        for (var k = 0; k < first.length && k + first.length < steps.length && same; k++) {
          final a = steps[k], b = steps[k + first.length];
          same = (b.beat - a.beat - len).abs() < 1e-6 && a.foot == b.foot && a.stepClass == b.stepClass &&
              a.turnDeg == b.turnDeg;
        }
        if (same) return len;
      }
    }
    return (preset.lastBeat / bpb).ceil() * bpb;
  }

  static double _ease(double t) => t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2;
}

class FloorMove {
  const FloorMove(this.index, this.foot, this.cls, this.beat, this.dur, this.from, this.to,
      {this.frame = 0, Offset? fromB, Offset? toB, this.headFrom = 0, this.headTo = 0})
      : fromB = fromB ?? from,
        toB = toB ?? to;
  final int index; // into Preset.steps
  final Role foot;
  final StepClass cls;
  final double beat; // landing
  final double dur; // swing length in beats
  final Offset from, to; // on the floor

  /// The way the dancer faced for this step (radians, anticlockwise), and
  /// [from] / [to] in that frame (forward = +y): the step's own geometry.
  final double frame;
  final Offset fromB, toB;

  /// The foot's heading before and after the step (radians, anticlockwise).
  final double headFrom, headTo;
}

class FootPose {
  const FootPose(this.pos, this.lift, this.move, this.previous, {this.progress = 1, this.heading = 0});
  final Offset pos;

  /// Which way the foot points (radians, anticlockwise from the front).
  final double heading;
  final double lift; // 0 planted .. ~1 top of the swing
  final FloorMove? move; // the move in progress or last landed
  final FloorMove? previous;
  final double progress; // through [move], 1 once landed
  bool get swinging => progress < 1 && move != null;
}
