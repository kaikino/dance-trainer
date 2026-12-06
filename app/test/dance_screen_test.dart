import 'package:dance_trainer/ble/fake_node.dart';
import 'package:dance_trainer/ble/node_client.dart';
import 'package:dance_trainer/ble/protocol.dart';
import 'package:dance_trainer/chart/step_chart.dart';
import 'package:dance_trainer/models/preset.dart';
import 'package:dance_trainer/screens/dance/dance_session.dart';
import 'package:dance_trainer/screens/dance_screen.dart';
import 'package:dance_trainer/screens/preset_screen.dart';
import 'package:dance_trainer/screens/summary_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'support/fake_platforms.dart';

Preset _loop() => Preset.fromJson({
      'id': 77,
      'name': 'Loop',
      'bpm': 120,
      'loop': true,
      'repeats': 8,
      'steps': [
        {'beat': 1.0, 'foot': 'L', 'class': 'forward'},
        {'beat': 2.0, 'foot': 'R', 'class': 'in_place'},
        {'beat': 3.0, 'foot': 'L', 'class': 'back'},
        {'beat': 4.0, 'foot': 'R', 'class': 'in_place'},
      ],
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  PathProviderPlatform.instance = FakeDocuments();
  installFakeAudio();

  test('disconnect banner names every missing node', () {
    expect(disconnectedText({}), isNull);
    expect(disconnectedText({Role.right}), 'Right ankle disconnected');
    expect(disconnectedText({Role.left, Role.right}), 'Both ankles disconnected');
  });

  test('summary tempo shows the slow-down as a range', () {
    expect(tempoLabel([], fallback: 96), '96 bpm');
    expect(tempoLabel([96, 96], fallback: 96), '96 bpm');
    expect(tempoLabel([96, 96, 76.8], fallback: 76.8), '96 → 77 bpm');
    expect(tempoLabel([96, 76.8, 61.4], fallback: 61.4), '96 → 61 bpm');
  });

  test('the progress bar fills from beat 1 to the end of the track and counts down the music left', () {
    // 10 beats of 500 ms after beat 1 to the end.
    expect(routineFraction(0.2, 11), 0); // count-in
    expect(routineFraction(1, 11), 0);
    expect(routineFraction(6, 11), 0.5);
    expect(routineFraction(12, 11), 1);
    expect(routineSecondsLeft(-2, 11, 500), 5); // the count-in is not counted
    expect(routineSecondsLeft(6, 11, 500), 3); // 2.5 s, rounded up
    expect(routineSecondsLeft(11, 11, 500), 0);
    expect(routineSecondsLeft(20, 11, 500), 0); // past the end
    expect(clockText(0), '0:00');
    expect(clockText(75), '1:15');
    expect(clockText(600), '10:00');
  });

  test('a touch is announced as a touch, so the same foot twice in a row reads as tap, then step', () {
    final p = Preset.fromJson({
      'id': 1,
      'name': 'T',
      'bpm': 120,
      'steps': [
        {'beat': 1.0, 'foot': 'L', 'class': 'side_in', 'weight': false},
        {'beat': 2.0, 'foot': 'L', 'class': 'side_out'},
      ],
    });
    final c = StepChartController(p)..tick(0);
    expect(c.spoken.value, startsWith('Next: left foot touch, '));
    c.tick(1.5);
    expect(c.spoken.value, isNot(contains('touch')));
    c.dispose();
  });

  testWidgets('the banner stays while any node is missing; Reconnect brings it back', (tester) async {
    final m = NodeManager(fake: true);
    for (final n in m.nodes) {
      (n as FakeNodeClient)
        ..pMissed = 0
        ..pWrong = 0
        ..pLate = 0;
    }
    await tester.runAsync(m.scanAndConnect);
    await tester.pumpWidget(MaterialApp(
        home: DanceScreen(manager: m, preset: _loop(), kind: SessionKind.performance, dancer: 't')));

    // Real time passes for the fake nodes and the clock; frames for the screen.
    Future<void> run(int ms) async {
      for (var t = 0; t < ms; t += 50) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    await run(2500); // synced, scheduled, started
    // The time left at the top: 32 beats + 2 of tail at 120 bpm is 16.5 s.
    expect(find.textContaining(RegExp(r'^0:1[0-7] left$')), findsOneWidget);
    expect(find.textContaining('disconnected'), findsNothing);

    await tester.runAsync(() async {
      await m.left.disconnect();
      await m.right.disconnect();
    });
    await run(100);
    expect(find.text('Both ankles disconnected'), findsOneWidget);

    await tester.runAsync((m.left as FakeNodeClient).connect);
    await run(500);
    expect(find.text('Right ankle disconnected'), findsOneWidget);
    expect(find.text('Left ankle reconnected'), findsOneWidget);

    await run(3500); // the good news fades; the missing node does not
    expect(find.text('Left ankle reconnected'), findsNothing);
    expect(find.text('Right ankle disconnected'), findsOneWidget);

    await tester.tap(find.text('Reconnect'));
    await run(1500);
    expect(m.right.connected, isTrue);
    expect(find.textContaining('disconnected'), findsNothing);
    expect(find.text('Right ankle reconnected'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await run(300);
    for (final n in m.nodes) {
      await tester.runAsync(n.disconnect);
    }
  });
}
