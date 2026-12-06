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
        [(17.0, -90), (35.0, 90), (53.0, -90)]);
  });

  test('the node judges a step whose foot turns as a turn: the turning step and the other foot catching up', () {
    final slide = Preset.fromJson(
        jsonDecode(File('assets/presets/electric_slide.json').readAsStringSync()) as Map<String, dynamic>);
    List<SchedStep> turns(Role r) =>
        slide.scheduleFor(r).where((s) => s.$2 == StepClass.turnOut || s.$2 == StepClass.turnIn).toList();
    // 17: left foot turns left (away from the right foot); 18: the right foot's scuff turns left too (towards).
    // 35/36: back to the front, the other way round. Twice through.
    expect(turns(Role.left), [
      (17.0, StepClass.turnOut, false), (35.0, StepClass.turnIn, false),
      (53.0, StepClass.turnOut, false), (71.0, StepClass.turnIn, false),
    ]);
    expect(turns(Role.right), [
      (18.0, StepClass.turnIn, true), (36.0, StepClass.turnOut, true),
      (54.0, StepClass.turnIn, true), (72.0, StepClass.turnOut, true),
    ]);
    // The chart still shows what the preset says the foot does.
    expect(slide.steps.firstWhere((s) => s.beat == 17).stepClass, StepClass.forward);
    // Routines without turns are scheduled as written.
    final grape = Preset.fromJson(
        jsonDecode(File('assets/presets/grapevine.json').readAsStringSync()) as Map<String, dynamic>);
    expect(grape.steps.every((s) => s.nodeClass == s.stepClass), isTrue);
  });

  for (final f in files) {
    test('${f.uri.pathSegments.last} has a description for the routine picker', () {
      final p = Preset.fromJson(jsonDecode(f.readAsStringSync()) as Map<String, dynamic>);
      expect(p.description, isNotEmpty);
      expect(p.description.length, lessThan(90), reason: 'two lines on the card');
    });
  }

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

List<String> danceProblems(List<Map<String, dynamic>> steps, {required bool loop, int repeats = 1}) {
  final problems = <String>[];
  final ordered = [...steps]..sort((a, b) => (a['beat'] as num).compareTo(b['beat'] as num));
  // Which feet may be holding the weight right now. Both at the start.
  var weight = {'L', 'R'};
  final fwd = {'L': 0, 'R': 0};
  final outward = <String>{}, inward = <String>{};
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
        fwd[foot] = fwd[foot]! +
            switch (cls) {
              StepClass.forward || StepClass.forwardOut || StepClass.forwardIn => 1,
              StepClass.back || StepClass.backOut || StepClass.backIn => -1,
              _ => 0,
            };
        switch (cls) {
          case StepClass.sideOut || StepClass.forwardOut || StepClass.backOut:
            outward.add(foot);
          case StepClass.sideIn || StepClass.forwardIn || StepClass.backIn || StepClass.cross || StepClass.crossBehind:
            inward.add(foot);
          default:
            break;
        }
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
      if (fwd[foot] != 0 && turn == 0) {
        problems.add('$foot ends each loop ${fwd[foot]} forward, so the feet drift');
      }
      if (outward.contains(foot) != inward.contains(foot)) {
        problems.add('$foot only ever moves ${outward.contains(foot) ? 'outward' : 'inward'}, so the feet drift');
      }
    }
  }
  return problems;
}
