import 'dart:convert';
import 'dart:io';

import 'package:dance_trainer/ble/protocol.dart';
import 'package:dance_trainer/models/preset.dart';
import 'package:flutter_test/flutter_test.dart';

/// Every preset must be danceable (docs/preset-format.md):
///  - a foot may only travel while the other foot can hold the weight. A
///    traveling step puts the weight on the stepping foot; in_place may or may
///    not (a step in place or a tap); a kick leaves it on the other foot; a
///    step marked "weight": false (a touch) leaves it on the other foot too.
///  - over one loop each foot's forward travel adds up to zero (forward/back 1,
///    a diagonal 1 forward or back), and a foot that moves sideways one way
///    also moves the other way, so the loop can repeat without the feet
///    drifting apart. Sideways steps vary in size (a cross plus a close undoes
///    two side steps in a grapevine), so sideways only the direction is checked:
///    side_out and the _out diagonals are outward; side_in, the _in diagonals
///    and both crosses inward.
void main() {
  final dir = Directory('assets/presets');
  final files = dir.listSync().whereType<File>().where((f) => f.path.endsWith('.json')).toList();

  test('there are presets', () => expect(files, isNotEmpty));

  for (final f in files) {
    test('${f.uri.pathSegments.last} is danceable', () {
      final j = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      final steps = (j['steps'] as List).cast<Map<String, dynamic>>();
      final problems = danceProblems(steps, loop: j['loop'] == true, repeats: j['repeats'] as int? ?? 1);
      expect(problems, isEmpty, reason: problems.join('\n'));
    });
  }

  test('a touch ("weight": false) goes to the node as a touch: judged if felt, never missed', () {
    final j = jsonDecode(File('assets/presets/grapevine.json').readAsStringSync()) as Map<String, dynamic>;
    final left = Preset.fromJson(j).scheduleFor(Role.left).take(4).toList();
    expect(left, [
      (2.0, StepClass.crossBehind, false), (4.0, StepClass.sideIn, true), // the close on 4 is a touch
      (5.0, StepClass.sideOut, false), (7.0, StepClass.sideOut, false),
    ]);
  });

  test('a routine that turns may travel, if the feet travel together and it ends facing the front', () {
    List<Map<String, dynamic>> walkBack({num turn = -90, String lastClass = 'forward'}) => [
          {'beat': 1, 'foot': 'R', 'class': 'back'},
          {'beat': 2, 'foot': 'L', 'class': 'back'},
          {'beat': 3, 'foot': 'R', 'class': 'back'},
          {'beat': 4, 'foot': 'L', 'class': lastClass, 'turn': turn},
        ];
    expect(danceProblems(walkBack(lastClass: 'back'), loop: true, repeats: 4), isEmpty);   // a square, back where it began
    expect(danceProblems(walkBack(lastClass: 'back'), loop: true, repeats: 3), isNotEmpty); // facing a side wall at the end
    expect(danceProblems(walkBack(), loop: true, repeats: 4), isNotEmpty);                   // L 0, R -2: the feet drift apart
    final slide = jsonDecode(File('assets/presets/electric_slide.json').readAsStringSync()) as Map<String, dynamic>;
    final p = Preset.fromJson(slide);
    // A quarter turn left, then back right: never facing away from the tablet.
    expect(p.steps.where((s) => s.turnDeg != 0).map((s) => (s.beat, s.turnDeg)).take(3),
        [(16.0, -90), (32.0, 90), (48.0, -90)]);
  });

  test('turns that cancel within a loop: travel must add up along the floor, not along the feet', () {
    // Forward, a quarter turn left, back, a quarter turn right: each foot goes
    // forward once and back once, but along different walls, so they part.
    final apart = [
      {'beat': 1, 'foot': 'L', 'class': 'forward', 'turn': -90},
      {'beat': 2, 'foot': 'R', 'class': 'forward'},
      {'beat': 3, 'foot': 'L', 'class': 'back', 'turn': 90},
      {'beat': 4, 'foot': 'R', 'class': 'back'},
    ];
    expect(danceProblems(apart, loop: true), isNotEmpty);
    // The same without the turns is a plain forward and back.
    final straight = [for (final s in apart) {...s}..remove('turn')];
    expect(danceProblems(straight, loop: true), isEmpty);
  });

  test('the node judges a step whose foot turns as a turn: the turning step and the other foot catching up', () {
    final slide = Preset.fromJson(
        jsonDecode(File('assets/presets/electric_slide.json').readAsStringSync()) as Map<String, dynamic>);
    List<SchedStep> turns(Role r) =>
        slide.scheduleFor(r).where((s) => s.$2 == StepClass.turnOut || s.$2 == StepClass.turnIn).toList();
    // 16: left foot turns left (away from the right foot); 17: the right foot comes round too (towards the
    // left foot), on the next grapevine's first side step. 32/33: back to the front, the other way round
    // (33 is the second time through's count 1). The routine ends on the left foot's last turn, on 64.
    expect(turns(Role.left), [
      (16.0, StepClass.turnOut, false), (32.0, StepClass.turnIn, false),
      (48.0, StepClass.turnOut, false), (64.0, StepClass.turnIn, false),
    ]);
    expect(turns(Role.right), [
      (17.0, StepClass.turnIn, false), (33.0, StepClass.turnOut, false),
      (49.0, StepClass.turnIn, false),
    ]);
    // The very first side step has no turn before it.
    expect(slide.scheduleFor(Role.right).first, (1.0, StepClass.sideOut, false));
    // The chart still shows what the preset says the foot does.
    expect(slide.steps.firstWhere((s) => s.beat == 16).stepClass, StepClass.forward);
    expect(slide.steps.firstWhere((s) => s.beat == 17).stepClass, StepClass.sideOut);
    // Before each turn only the right foot taps; the left steps straight into the turn.
    expect([for (final s in slide.steps.where((s) => s.beat >= 14 && s.beat <= 16)) (s.foot, s.stepClass, s.weight)], [
      (Role.right, StepClass.forward, false), (Role.right, StepClass.inPlace, true),
      (Role.left, StepClass.forward, true),
    ]);
    // Routines without turns are scheduled as written.
    final grape = Preset.fromJson(
        jsonDecode(File('assets/presets/grapevine.json').readAsStringSync()) as Map<String, dynamic>);
    expect(grape.steps.every((s) => s.nodeClass == s.stepClass), isTrue);
  });

  for (final f in files) {
    test('${f.uri.pathSegments.last} has a description for the routine picker', () {
      final p = Preset.fromJson(jsonDecode(f.readAsStringSync()) as Map<String, dynamic>);
      expect(p.description, isNotEmpty);
      expect(p.description.length, lessThan(120), reason: 'three lines on the card');
    });
  }

  test('the chart shows which way the dancer turns, on both steps of each turn', () {
    final slide = Preset.fromJson(
        jsonDecode(File('assets/presets/electric_slide.json').readAsStringSync()) as Map<String, dynamic>);
    final turning = {for (final s in slide.steps) if (s.turnsLeft != null) (s.beat, s.foot): s.turnsLeft};
    // Quarter turn left on 16 (left foot) and 17 (right foot catching up),
    // back to the front turning right on 32 and 33. Twice through; the last
    // turn, on 64, has no step after it.
    expect(turning, {
      (16.0, Role.left): true, (17.0, Role.right): true,
      (32.0, Role.left): false, (33.0, Role.right): false,
      (48.0, Role.left): true, (49.0, Role.right): true,
      (64.0, Role.left): false,
    });
    // Each turn's left and right match the way the preset turns the dancer.
    for (final s in slide.steps.where((s) => s.turnDeg != 0)) {
      expect(s.turnsLeft, s.turnDeg < 0, reason: 'beat ${s.beat}: "turn" < 0 is left');
    }
    // Routines without turns have none on the chart.
    final grape = Preset.fromJson(
        jsonDecode(File('assets/presets/grapevine.json').readAsStringSync()) as Map<String, dynamic>);
    expect(grape.steps.where((s) => s.turnsLeft != null), isEmpty);
  });

  test('the routine picker lists the routines in their set order, with names in title case', () {
    final presets = Preset.inOrder(
        [for (final f in files..sort((a, b) => a.path.compareTo(b.path))) Preset.fromJson(jsonDecode(f.readAsStringSync()) as Map<String, dynamic>)]);
    expect(presets.map((p) => p.name), [
      'Box Step',
      'Grapevine',
      'Forward and Back',
      'Side to Side',
      'Electric Slide',
      'Box Step 2',
      'Grapevine 2',
    ]);
    expect(presets.map((p) => p.order).toSet().length, presets.length, reason: 'no two routines share a place');
  });

  test('routines without an order come after the ordered ones, as given', () {
    Preset p(int id, int? order) => Preset(id, 'p$id', 96, 4, const [], order: order);
    expect(Preset.inOrder([p(1, null), p(2, 2), p(3, null), p(4, 1)]).map((p) => p.id), [4, 2, 1, 3]);
  });

  test('a description is optional and survives a tempo change', () {
    Map<String, dynamic> j(String? d) => {
          'id': 1,
          'name': 'T',
          'bpm': 100,
          if (d != null) 'description': d,
          'steps': [
            {'beat': 1, 'foot': 'L', 'class': 'forward'},
          ],
        };
    expect(Preset.fromJson(j(null)).description, '');
    final p = Preset.fromJson(j(' Walk forward. '));
    expect(p.description, 'Walk forward.');
    expect(p.withTempo(0.8).description, 'Walk forward.');
  });

  test('the old box step is caught', () {
    final box = [
      for (final (b, foot, cls) in [
        (1, 'L', 'forward'), (2, 'R', 'side_out'), (3, 'L', 'in_place'),
        (4, 'R', 'back'), (5, 'L', 'side_out'), (6, 'R', 'in_place'),
      ])
        {'beat': b, 'foot': foot, 'class': cls},
    ];
    expect(danceProblems(box, loop: true), isNotEmpty);
  });
}

/// One foot's travel along one axis of the floor over a loop.
class _Travel {
  int total = 0; // forward and back steps, signed
  final ways = <int>{}; // the directions it ever moved in (+1 / -1)
  bool sideways = false; // some of it was sideways steps, whose size varies
}

List<String> danceProblems(List<Map<String, dynamic>> steps, {required bool loop, int repeats = 1}) {
  final problems = <String>[];
  final ordered = [...steps]..sort((a, b) => (a['beat'] as num).compareTo(b['beat'] as num));
  // Which feet may be holding the weight right now. Both at the start.
  var weight = {'L', 'R'};
  final fwd = {'L': 0, 'R': 0};
  final outward = <String>{}, inward = <String>{};
  // The same travel along the floor's two axes (0: the way the dancer faces at
  // the start, 1: across it), for a routine that turns and comes back within a
  // loop (the Electric Slide: a wall facing the front, a wall facing left).
  // Per foot and axis: the forward/back total, which ways it ever moved, and
  // whether any of that was sideways (sideways steps vary in size).
  var facing = 0; // degrees, + = left; quarter turns
  final along = {
    for (final f in ['L', 'R']) f: [_Travel(), _Travel()],
  };
  // Two passes when looping, so the step from the end back to the start is checked.
  for (var pass = 0; pass < (loop ? 2 : 1); pass++) {
    for (final s in ordered) {
      final foot = s['foot'] as String, other = foot == 'L' ? 'R' : 'L';
      final cls = stepClassNames[s['class']];
      if (cls == null) {
        problems.add('beat ${s['beat']}: unknown class ${s['class']}');
        continue;
      }
      if (!weight.contains(other)) {
        problems.add('beat ${s['beat']}: $foot ${s['class']} while all the weight is on $foot');
      }
      if (pass == 0) {
        final f = switch (cls) {
          StepClass.forward || StepClass.forwardOut || StepClass.forwardIn => 1,
          StepClass.back || StepClass.backOut || StepClass.backIn => -1,
          _ => 0,
        };
        final out = switch (cls) {
          StepClass.sideOut || StepClass.forwardOut || StepClass.backOut => 1,
          StepClass.sideIn || StepClass.forwardIn || StepClass.backIn || StepClass.cross || StepClass.crossBehind => -1,
          _ => 0,
        };
        fwd[foot] = fwd[foot]! + f;
        if (out > 0) outward.add(foot);
        if (out < 0) inward.add(foot);
        // On the floor: a step travels the way the dancer faces before any
        // turn on it (as FloorPlan draws it). Facing q quarter turns left,
        // forward is along axis q % 2 and the dancer's right along the other.
        final q = (facing ~/ 90) % 4;
        if (f != 0) {
          final t = along[foot]![q % 2], way = q < 2 ? f : -f;
          t.total += way;
          t.ways.add(way);
        }
        if (out != 0) {
          final t = along[foot]![(q + 1) % 2];
          final right = q == 1 || q == 2 ? 1 : -1;
          t.ways.add(out * (foot == 'R' ? right : -right));
          t.sideways = true;
        }
        facing -= (s['turn'] as num? ?? 0).round();
      }
      weight = s['weight'] == false
          ? {other}
          : switch (cls) {
              StepClass.inPlace => {'L', 'R'},
              StepClass.kick || StepClass.none => {other},
              _ => {foot},
            };
    }
  }
  // A routine that turns (the Electric Slide's quarter turn to the next wall)
  // may travel each loop: the turns bring the path round. Then both feet must
  // travel together (the same forward total, so they do not drift apart), and
  // the turns over every repeat must add up to whole circles (ending facing
  // the front again).
  final turn = steps.fold<num>(0, (t, s) => t + (s['turn'] as num? ?? 0));
  if (loop && turn != 0) {
    if ((turn * repeats) % 360 != 0) {
      problems.add('turns ${turn * repeats}° over $repeats repeats: not facing the front at the end');
    }
    if (fwd['L'] != fwd['R']) {
      problems.add('L ends each loop ${fwd['L']} forward and R ${fwd['R']}, so the feet drift apart');
    }
  }
  if (loop) {
    for (final foot in ['L', 'R']) {
      // Without a turn left over, the loop must end where it began. Along an
      // axis the foot only walks forward and back on, that travel adds up to
      // zero (with no turns at all: the forward travel, as ever). Along one it
      // also steps sideways on (after a turn, one wall's sideways is the other
      // wall's forward), sizes vary, so it must only go both ways.
      for (var a = 0; a < 2 && turn == 0; a++) {
        final t = along[foot]![a];
        if (!t.sideways && t.total != 0) {
          problems.add('$foot ends each loop ${t.total} forward${a == 0 ? '' : ' along the side wall'}, '
              'so the feet drift');
        } else if (t.sideways && t.ways.length == 1) {
          problems.add('$foot only ever moves one way ${a == 0 ? 'front to back' : 'side to side'} on the floor, '
              'so the feet drift');
        }
      }
      if (outward.contains(foot) != inward.contains(foot)) {
        problems.add('$foot only ever moves ${outward.contains(foot) ? 'outward' : 'inward'}, so the feet drift');
      }
    }
  }
  return problems;
}
