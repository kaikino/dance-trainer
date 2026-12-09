import 'dart:math';
import 'dart:convert';
import 'dart:io';

import 'package:dance_trainer/ble/protocol.dart';
import 'package:dance_trainer/chart/floor_plan.dart';
import 'package:dance_trainer/models/preset.dart';
import 'package:flutter_test/flutter_test.dart';

Preset load(String name) =>
    Preset.fromJson(jsonDecode(File('assets/presets/$name').readAsStringSync()) as Map<String, dynamic>);

void main() {
  final files = Directory('assets/presets').listSync().whereType<File>().where((f) => f.path.endsWith('.json'));

  for (final f in files) {
    final name = f.uri.pathSegments.last;
    test('$name: no drift: each loop, every step lands where it did the loop before', () {
      final plan = FloorPlan(load(name));
      final loop = plan.loopBeats;
      // A routine without turns also ends each loop with both feet where they
      // started. (One that turns may be mid-turn there: the Electric Slide's
      // right foot comes round on the next loop's first step.)
      if (plan.moves.every((m) => m.headTo == 0)) {
        final end = loop + 1 - FloorPlan.liftBeats - 0.05; // landed, before the next loop's first swing
        for (final foot in Role.values) {
          final d = (plan.foot(foot, end).pos - plan.start[foot]!).distance;
          expect(d, lessThan(1e-9), reason: '$foot off by $d m');
        }
      }
      final later = plan.moves.where((m) => m.beat > loop).toList();
      expect(later, isNotEmpty, reason: 'the routine has a second loop to compare');
      for (final m in later) {
        final before = plan.moves.firstWhere((f) => f.foot == m.foot && (f.beat - (m.beat - loop)).abs() < 1e-6);
        final d = (m.to - before.to).distance;
        expect(d, lessThan(1e-9), reason: 'beat ${m.beat}: ${m.foot} lands $d m from where it did on ${before.beat}');
      }
    });
  }

  test('electric slide: a quarter turn left, then back right to the front; never facing away', () {
    final plan = FloorPlan(load('electric_slide.json'));
    expect(plan.loopBeats, 32);                       // 2 walls x 16 counts: left, then front again
    for (final m in plan.moves) {
      expect(m.headTo.abs(), lessThanOrEqualTo(pi / 2 + 1e-9), reason: 'beat ${m.beat}');
    }
    expect(plan.foot(Role.left, 32.1).heading, closeTo(0, 1e-9));
    // The turn goes straight into the next grapevine: its first side step, on
    // 17, is the right foot coming round.
    const after = 17.1;                               // 17 landed, before the cross behind lifts
    final l = plan.foot(Role.left, after), r = plan.foot(Role.right, after);
    expect(l.heading, closeTo(pi / 2, 1e-9));         // facing the left wall
    expect(r.heading, closeTo(pi / 2, 1e-9));
    // Level across the new facing: the right foot a side step out on the dancer's right (towards the old front).
    final across = FloorPlan.rotate(r.pos - l.pos, -pi / 2);
    expect(across.dx, closeTo(FloorPlan.gap + FloorPlan.side, 1e-9));
    expect(across.dy, closeTo(0, 1e-9));
    // Back at the front, the second time through starts on the same spot as the first.
    final again = plan.moves.firstWhere((m) => m.beat == 33.0), first = plan.moves.firstWhere((m) => m.beat == 1.0);
    expect((again.to - first.to).distance, lessThan(1e-9));
    expect(again.headTo, closeTo(0, 1e-9));
  });

    test('box step: a 6-beat loop, the right foot lands forward and out on 2', () {
    final plan = FloorPlan(load('box_step.json'));
    expect(plan.loopBeats, 6);
    final r = plan.foot(Role.right, 2.0).pos;
    expect(r.dy, closeTo(FloorPlan.stride, 1e-9));
    expect(r.dx, greaterThan(FloorPlan.gap / 2));
  });

  test('grapevine: the left foot crosses behind the right, then closes sideways', () {
    final plan = FloorPlan(load('grapevine.json'));
    final l = plan.foot(Role.left, 2.0).pos, r = plan.foot(Role.right, 2.0).pos;
    expect(l.dy, lessThan(r.dy));
    expect(l.dx, greaterThanOrEqualTo(r.dx));
    // The close on 4: mostly inward (to the right), ending almost together.
    final close = plan.moves.firstWhere((m) => m.beat == 4.0);
    final d = close.to - close.from;
    expect(d.dx, greaterThan(d.dy.abs()));
    expect((plan.foot(Role.right, 4.0).pos - close.to).distance, closeTo(FloorPlan.gap, 1e-9));
    // Halfway through the swing it is already level, sliding in.
    final half = plan.foot(Role.left, close.beat - close.dur / 2).pos;
    expect(half.dy, closeTo(close.to.dy, 0.03));
  });

  test('a swing lifts the foot and lands on the beat', () {
    final plan = FloorPlan(load('basic_step.json'));
    expect(plan.foot(Role.left, 0.75).lift, greaterThan(0.5));
    expect(plan.foot(Role.left, 1.0).lift, 0);
    expect(plan.upcoming(1.0, 1).single.beat, 2.0);
  });
}
