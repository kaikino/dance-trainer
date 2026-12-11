import 'dart:convert';
import 'dart:io';

import 'package:dance_trainer/ble/node_client.dart';
import 'package:dance_trainer/ble/protocol.dart';
import 'package:dance_trainer/main.dart';
import 'package:dance_trainer/models/preset.dart';
import 'package:dance_trainer/models/session_kind.dart';
import 'package:dance_trainer/models/session_score.dart';
import 'package:dance_trainer/screens/profile_history_screen.dart';
import 'package:dance_trainer/store/history.dart';
import 'package:dance_trainer/store/profiles.dart';
import 'package:dance_trainer/store/settings.dart';
import 'package:dance_trainer/ui/dates.dart';
import 'package:dance_trainer/ui/progress_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'support/fake_platforms.dart';

/// Two bars: side out and cross for each foot.
final preset = Preset(99, 'Mixed', 120, 4, [
  for (var b = 1; b <= 8; b++)
    PresetStep(b.toDouble(), b.isOdd ? Role.left : Role.right, b <= 4 ? StepClass.sideOut : StepClass.cross),
]);

StepEvent ev(int seq, Verdict v, StepClass expected, {StepClass did = StepClass.forward, int errMs = 0}) =>
    StepEvent(seq, 0, did, 200, expected, errMs, v);

/// A session.json for [preset] with [verdicts] (one per step, in order).
Map<String, dynamic> sessionJson(String id, DateTime when, List<Verdict> verdicts,
    {String? profileId, String dancer = 'x', SessionKind kind = SessionKind.performance, bool complete = true}) {
  final s = SessionScore(preset);
  for (var i = 0; i < verdicts.length; i++) {
    final step = preset.steps[i];
    // An off-beat step is one outside the app's own window too (timingWindowMs).
    s.add(step.foot, ev(i, verdicts[i], step.stepClass, errMs: verdicts[i] == Verdict.offBeat ? 250 : 0), step.beat);
  }
  final score = HistoryEntry.summarize(s, kind: kind, complete: complete, bpms: [120]);
  score['ended_at_ms'] = when.millisecondsSinceEpoch;
  return jsonDecode(jsonEncode({
    'session_id': id,
    'dancer': dancer,
    if (profileId != null) 'profile_id': profileId,
    'preset_id': preset.id,
    'preset_name': preset.name,
    'segments': [
      {'from_beat': 1, 't0_app_ms': when.millisecondsSinceEpoch, 'bpm': 120},
    ],
    'score': score,
  })) as Map<String, dynamic>;
}

const c = Verdict.correct, w = Verdict.wrongStep, m = Verdict.missed;

void main() {
  late FakeDocuments docs;
  setUp(() {
    docs = FakeDocuments();
    PathProviderPlatform.instance = docs;
    Profiles.current.value = null;
  });

  Future<void> write(Map<String, dynamic> j) async {
    final dir = Directory('${docs.root.path}/sessions/${j['session_id']}');
    await dir.create(recursive: true);
    await File('${dir.path}/session.json').writeAsString(jsonEncode(j));
  }

  group('profiles', () {
    test('are added, listed oldest first and removed', () async {
      expect(await Profiles.load(), isEmpty);
      final a = await Profiles.add('  Zoe ');
      final b = await Profiles.add('Sam');
      expect(a.name, 'Zoe');
      expect((await Profiles.load()).map((p) => p.name), ['Zoe', 'Sam']);
      Profiles.current.value = b;
      await Profiles.remove(b.id);
      expect((await Profiles.load()).map((p) => p.name), ['Zoe']);
      expect(Profiles.current.value, isNull);
    });

    test('names must be non-empty, short and unique (case ignored)', () async {
      await Profiles.add('Zoe');
      final all = await Profiles.load();
      expect(Profiles.problemWith('   ', all), isNotNull);
      expect(Profiles.problemWith('zoe', all), contains('already'));
      expect(Profiles.problemWith('x' * (Profiles.maxNameLength + 1), all), isNotNull);
      expect(Profiles.problemWith('Sam', all), isNull);
      expect(() => Profiles.add('ZOE'), throwsArgumentError);
    });

    test('an unreadable profiles file reads as none', () async {
      await File('${docs.root.path}/profiles.json').writeAsString('not json');
      expect(await Profiles.load(), isEmpty);
    });

    test('history is filtered to a profile; old sessions go by dancer name', () async {
      final zoe = await Profiles.add('Zoe');
      final sam = await Profiles.add('Sam');
      final t = DateTime(2026, 11, 1);
      await write(sessionJson('a', t, [c, c], profileId: zoe.id));
      await write(sessionJson('b', t, [c, c], profileId: sam.id));
      await write(sessionJson('c', t, [c, c], dancer: 'zoe')); // before profiles
      await write(sessionJson('d', t, [c, c], dancer: 'dancer'));
      expect((await SessionHistory.load(profile: zoe)).map((e) => e.sessionId).toSet(), {'a', 'c'});
      expect((await SessionHistory.load(profile: sam)).map((e) => e.sessionId).toSet(), {'b'});
      // No profile picked: everyone's.
      expect((await SessionHistory.load()).length, 4);
      // The profile dancing now is the default.
      Profiles.current.value = sam;
      expect((await SessionHistory.load()).map((e) => e.sessionId), ['b']);
    });
  });

  group('saved results', () {
    test('a score survives session.json and rebuilds the same summary', () {
      final s = SessionScore(preset);
      s.add(Role.left, ev(0, m, StepClass.sideOut), 1);
      s.rewind(1);
      s.add(Role.left, ev(0, c, StepClass.sideOut, did: StepClass.sideOut, errMs: 30), 1);
      s.add(Role.right, ev(1, w, StepClass.sideOut, did: StepClass.cross), 2);
      s.add(Role.left, ev(2, Verdict.offBeat, StepClass.sideOut, errMs: 250), 3);
      s.add(Role.left, ev(3, Verdict.extra, StepClass.none), 3.5);
      final j = jsonDecode(jsonEncode(s.toJson())) as Map<String, dynamic>;
      final r = SessionScore.restore(preset, j);
      expect(r.judged, s.judged);
      expect(r.accuracy, s.accuracy);
      expect(r.firstTryAccuracy, s.firstTryAccuracy);
      expect(r.meanTimingMs, s.meanTimingMs);
      expect(r.extras, 1);
      expect(r.rewindsByBar, s.rewindsByBar);
      expect(r.hardestBar, s.hardestBar);
      for (final v in Verdict.values) {
        expect(r.count(v), s.count(v), reason: '$v');
      }
      final a = r.mistakesByStep(), b = s.mistakesByStep();
      expect(a.length, b.length);
      expect(a.first.didInstead, b.first.didInstead);
    });

    test('a past session is scored again from its saved results: an off-beat step earns half', () {
      const o = Verdict.offBeat;
      final j = sessionJson('old', DateTime(2026, 11, 1), [c, c, o, o, w, m, c, c]);
      final saved = j['score'] as Map<String, dynamic>;
      // As it was saved when only correct steps counted: 4 of 8.
      saved['accuracy'] = 0.5;
      saved['first_try_accuracy'] = 0.5;
      final e = HistoryEntry.fromSession(j)!;
      expect(e.accuracy, (4 + 2 * 0.5) / 8);
      expect(e.firstTryAccuracy, 0.625);
      expect(e.headline, 0.625);
      expect(e.byStep[StepClass.sideOut], (credit: 3.0, judged: 4)); // correct, correct, off beat, off beat
      expect(e.byStep[StepClass.cross], (credit: 2.0, judged: 4));
      // Saved before per-step results were: its own number is all there is.
      saved.remove('results');
      expect(HistoryEntry.fromSession(j)!.accuracy, 0.5);
    });

    test('a past session is graded again with the app\'s timing window, from the timing it saved', () {
      const o = Verdict.offBeat;
      // As saved when the node's verdict was kept: side outs off beat by
      // 160, -165, 180 and 205 ms, then four correct crosses.
      List<int> row(int i, Verdict v, int ms, StepClass expected) => [i, v.index, expected.index, ms, v.index, expected.index];
      final score = <String, dynamic>{
        'kind': 'performance',
        'complete': true,
        'judged': 8,
        'steps': 8,
        'accuracy': 0.5,
        'first_try_accuracy': 0.5,
        'ended_at_ms': 0,
        'results': [
          row(0, o, 160, StepClass.sideOut),
          row(1, o, -165, StepClass.sideOut),
          row(2, o, 180, StepClass.sideOut),
          row(3, o, 205, StepClass.sideOut),
          for (var i = 4; i < 8; i++) row(i, c, 0, StepClass.cross),
        ],
      };
      final e = HistoryEntry.fromSession({'session_id': 'old', 'preset_id': 99, 'preset_name': 'Mixed', 'score': score})!;
      // Three of the four are inside the window (200 ms late, 180 early): correct now.
      // The last is still off beat, for half.
      expect(e.accuracy, (7 + 0.5) / 8);
      expect(e.firstTryAccuracy, (7 + 0.5) / 8);
      expect(e.byStep[StepClass.sideOut], (credit: 3.5, judged: 4));
      expect(e.byStep[StepClass.cross], (credit: 4.0, judged: 4));
      // Its summary, opened again, counts them the same way.
      final r = SessionScore.restore(preset, score);
      expect(r.count(Verdict.correct), 7);
      expect(r.count(o), 1);
      expect(r.latest[3]!.verdict, o);
      expect(r.firstTry[0], Verdict.correct);
      expect(r.accuracy, e.accuracy);
      // A first try that differed from the latest keeps the verdict it was saved with.
      expect(savedResult([0, o.index, 2, 160, w.index, 2])!.first, w);
      expect(savedResult([0, o.index, 2, 160, -1, 2])!.first, isNull);
      expect(savedResult('junk'), isNull);
      // And the other way: saved as correct under a wider window, off beat by this one.
      expect(savedResult([0, c.index, 2, 205, c.index, 2])!.verdict, o);
      expect(savedResult([0, c.index, 2, 205, c.index, 2])!.first, o);
      expect(savedResult([0, c.index, 2, -185, c.index, 2])!.verdict, o);
      expect(savedResult([0, c.index, 2, -180, c.index, 2])!.verdict, c);
    });

    test('rows that do not fit the routine are skipped', () {
      final r = SessionScore.restore(preset, {
        'results': [
          [99, 1, 2, 0, -1, 2], // no step 99
          [0, 42, 2, 0, -1, 2], // no verdict 42
          'junk',
          [1, Verdict.correct.index, 4, 0, -1, 4],
        ],
      });
      expect(r.judged, 1);
    });

    test('a turning step is saved and counted as the turn the node judges', () {
      final turning = const Preset(98, 'Turn', 120, 4, [
        const PresetStep(1, Role.left, StepClass.forward, turnDeg: 90, nodeClass: StepClass.turnOut),
        const PresetStep(2, Role.right, StepClass.forward),
      ]);
      final s = SessionScore(turning)
        ..add(Role.left, ev(0, c, StepClass.turnOut, did: StepClass.turnOut), 1)
        ..add(Role.right, ev(0, w, StepClass.forward, did: StepClass.back), 2);
      final j = jsonDecode(jsonEncode(s.toJson())) as Map<String, dynamic>;
      final tally = HistoryEntry.tallyByStep(j, practice: false);
      expect(tally[StepClass.turnOut], (credit: 1.0, judged: 1));
      expect(tally[StepClass.forward], (credit: 0.0, judged: 1));
      final r = SessionScore.restore(turning, j);
      expect(r.latest[0]!.expectedClass, StepClass.turnOut);
      expect(r.mistakesByStep().single.step, StepClass.forward);
    });

    test('per step type tallies use first tries in Practice', () {
      final score = {
        'results': [
          // step, latest verdict, danced, timing, first try, expected
          [0, c.index, 4, 0, w.index, StepClass.sideOut.index],
          [1, c.index, 4, 0, c.index, StepClass.sideOut.index],
          [4, m.index, 0, 0, m.index, StepClass.cross.index],
        ],
      };
      final perf = HistoryEntry.tallyByStep(score, practice: false);
      expect(perf[StepClass.sideOut], (credit: 2.0, judged: 2));
      expect(perf[StepClass.cross], (credit: 0.0, judged: 1));
      expect(HistoryEntry.tallyByStep(score, practice: true)[StepClass.sideOut], (credit: 1.0, judged: 2));
    });
  });

  group('step insights', () {
    HistoryEntry entry(int day, Map<StepClass, StepTally> byStep) => HistoryEntry(
          sessionId: '$day',
          date: DateTime(2026, 11, day),
          presetId: 99,
          presetName: 'Mixed',
          kind: SessionKind.performance,
          complete: true,
          accuracy: 1,
          firstTryAccuracy: 1,
          judged: 8,
          steps: 8,
          bpmMin: 120,
          bpmMax: 120,
          byStep: byStep,
        );
    StepTally t(num credit, int judged) => (credit: credit.toDouble(), judged: judged);

    test('a clear gain from the first sessions to the latest is improved', () {
      final out = stepInsights([
        entry(1, {StepClass.sideOut: t(2, 4)}),
        entry(2, {StepClass.sideOut: t(3, 4)}),
        entry(3, {StepClass.sideOut: t(4, 4)}),
      ]);
      expect(out.single.step, StepClass.sideOut);
      expect(out.single.kind, StepTrendKind.improved);
      expect(out.single.before, 0.5);
      expect(out.single.now, 1.0);
    });

    test('still low lately is needs work; steady and good says nothing', () {
      final out = stepInsights([
        entry(1, {StepClass.cross: t(2, 4), StepClass.sideOut: t(4, 4)}),
        entry(2, {StepClass.cross: t(2, 4), StepClass.sideOut: t(4, 4)}),
      ]);
      expect(out.single.step, StepClass.cross);
      expect(out.single.kind, StepTrendKind.needsWork);
    });

    test('one session, or too few steps, decides nothing', () {
      expect(stepInsights([entry(1, {StepClass.cross: t(0, 8)})]), isEmpty);
      expect(
          stepInsights([
            entry(1, {StepClass.cross: t(0, 2)}),
            entry(2, {StepClass.cross: t(2, 2)}),
          ]),
          isEmpty);
    });

    test('recent is the latest 6 sessions, or all of them when there are no more', () {
      final newestFirst = [for (var d = 8; d >= 1; d--) entry(d, {StepClass.cross: t(d <= 2 ? 0 : 4, 4)})];
      expect(averagingWindow(newestFirst, recent: false).length, 8);
      expect(averagingWindow(newestFirst, recent: true).map((e) => e.sessionId), ['8', '7', '6', '5', '4', '3']);
      expect(averagingWindow(newestFirst.take(6).toList(), recent: true).length, 6);
      expect(averagingWindow(newestFirst.take(4).toList(), recent: true).length, 4);
      // Step types are pooled over the same sessions.
      final overall = stepAverages(averagingWindow(newestFirst, recent: false)).single;
      expect((overall.credit, overall.judged, overall.sessions), (24.0, 32, 8));
      final recent = stepAverages(averagingWindow(newestFirst, recent: true)).single;
      expect((recent.credit, recent.judged, recent.sessions), (24.0, 24, 6));
      expect(recent.accuracy, 1.0);
    });

    test('the average score is the mean of the sessions that have one', () {
      HistoryEntry scored(double? a) => HistoryEntry(
          sessionId: '$a', date: DateTime(2026), presetId: 1, presetName: 'x', kind: SessionKind.performance,
          complete: true, accuracy: a, firstTryAccuracy: a, judged: 8, steps: 8, bpmMin: 1, bpmMax: 1);
      expect(averageScore([scored(0.5), scored(null), scored(1.0)]), 0.75);
      expect(averageScore([scored(null)]), isNull);
      expect(averageScore([]), isNull);
    });

    test('the two best and the two worst step types, never the same one twice', () {
      StepAverage a(StepClass s, num credit) => (step: s, credit: credit.toDouble(), judged: 10, sessions: 2);
      final five = [
        a(StepClass.forward, 9), a(StepClass.back, 4), a(StepClass.sideOut, 10),
        a(StepClass.sideIn, 7), a(StepClass.cross, 2),
      ];
      var h = stepHighlights(five);
      expect(h.best.map((x) => x.step), [StepClass.sideOut, StepClass.forward]);
      expect(h.worst.map((x) => x.step), [StepClass.cross, StepClass.back]);
      h = stepHighlights(five.take(3).toList()); // forward 9, back 4, side out 10
      expect(h.best.map((x) => x.step), [StepClass.sideOut, StepClass.forward]);
      expect(h.worst.map((x) => x.step), [StepClass.back]);
      h = stepHighlights(five.take(1).toList());
      expect((h.best.length, h.worst.length), (1, 0));
      expect(stepHighlights([]).best, isEmpty);
    });

    test('improved comes before needs work; a step can only be one', () {
      final out = stepInsights([
        entry(1, {StepClass.cross: t(1, 4), StepClass.kick: t(1, 4)}),
        entry(2, {StepClass.cross: t(4, 4), StepClass.kick: t(1, 4)}),
      ]);
      expect(out.map((i) => (i.step, i.kind)), [
        (StepClass.cross, StepTrendKind.improved),
        (StepClass.kick, StepTrendKind.needsWork),
      ]);
    });
  });

  group('screens', () {
    /// Pumps with real time passing (the screens read files) until [f]
    /// finds something, for up to about two seconds.
    Future<void> waitFor(WidgetTester tester, Finder f) => tester.runAsync(() async {
          for (var k = 0; k < 100 && f.evaluate().isEmpty; k++) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
            await tester.pump();
          }
        });

    testWidgets('home lists the profiles and + adds one by name', (tester) async {
      AppSettings.onboardingSeen = true; // no How to wear on top of the connect screen
      await tester.runAsync(() => Profiles.add('Zoe'));
      await tester.runAsync(() => tester.pumpWidget(DanceTrainerApp(manager: NodeManager(fake: true))));
      await waitFor(tester, find.text('Zoe'));
      expect(find.text('Zoe'), findsOneWidget);
      expect(find.text("Who's dancing?"), findsOneWidget);

      await tester.tap(find.text('New profile'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add'));
      await tester.pump();
      expect(find.text('Enter a name'), findsOneWidget); // empty name refused
      await tester.enterText(find.byType(TextField), 'zoe');
      await tester.pump();
      expect(find.text('There is already a profile called zoe'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Sam');
      await tester.tap(find.text('Add'));
      await waitFor(tester, find.text('Dancing as Sam'));
      // Added and opened: the connect screen, dancing as Sam, with history.
      expect(Profiles.current.value?.name, 'Sam');
      expect(find.text('Dancing as Sam'), findsOneWidget);
      expect(find.text('View history'), findsOneWidget);
      expect((await tester.runAsync(Profiles.load))!.map((p) => p.name), ['Zoe', 'Sam']);
    });

    testWidgets('history shows each dance folded, its graph and step notes', (tester) async {
      final zoe = (await tester.runAsync(() async {
        final p = await Profiles.add('Zoe');
        await write(sessionJson('s1', DateTime(2026, 11, 1), [w, w, c, c, m, m, w, c], profileId: p.id));
        await write(sessionJson('s2', DateTime(2026, 11, 2), [c, c, c, c, m, w, m, c], profileId: p.id));
        return p;
      }))!;
      await tester.runAsync(() => tester.pumpWidget(
          MaterialApp(home: ProfileHistoryScreen(manager: NodeManager(fake: true), profile: zoe))));
      await waitFor(tester, find.text('Mixed'));
      expect(find.text("Zoe's History"), findsOneWidget);
      expect(find.text('SCORE OVER TIME'), findsNothing); // folded
      expect(find.text('SESSIONS'), findsNothing); // no list of every session under the dances
      await tester.tap(find.text('Mixed').first);
      await tester.pumpAndSettle();
      expect(find.text('SCORE OVER TIME'), findsOneWidget);
      // Side out 6 of 8, cross 2 of 8: with two step types, one best and one worst.
      expect(find.text('Your side out is one of your best steps'), findsOneWidget);
      expect(find.text('You still need to work on your cross in front'), findsOneWidget);
      // The overall average by default: 3 of 8 and 5 of 8 correct.
      expect(find.text('Overall Average'), findsOneWidget);
      expect(find.text('50%'), findsOneWidget);
      expect(find.text('8 judged over 2 sessions'), findsNWidgets(2));
      // Nothing about Practice and Performance any more.
      expect(find.textContaining('Performance'), findsNothing);
      // The dance's sessions are folded inside it.
      expect(find.text('Sessions'), findsOneWidget);
      expect(find.byIcon(Icons.emoji_events_rounded), findsNothing);
      await tester.ensureVisible(find.text('Sessions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sessions'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.emoji_events_rounded), findsNWidgets(2)); // one row per session
      expect(find.textContaining('Performance'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('history: Recent averages the latest 6 sessions, for the score and each step type', (tester) async {
      final zoe = (await tester.runAsync(() async {
        final p = await Profiles.add('Zoe');
        // Two early sessions with every step wrong, then six with every step right.
        for (var d = 1; d <= 8; d++) {
          await write(sessionJson('s$d', DateTime(2026, 11, d), List.filled(8, d <= 2 ? w : c), profileId: p.id));
        }
        // And the latest of all ended early: it is not part of the history at all.
        await write(sessionJson('early', DateTime(2026, 11, 9), [w, w], profileId: p.id, complete: false));
        return p;
      }))!;
      await tester.runAsync(() => tester.pumpWidget(
          MaterialApp(home: ProfileHistoryScreen(manager: NodeManager(fake: true), profile: zoe))));
      await waitFor(tester, find.text('Mixed'));
      await tester.tap(find.text('Mixed').first);
      await tester.pumpAndSettle();
      expect(find.text('Overall Average'), findsOneWidget);
      expect(find.text('All 8 sessions'), findsOneWidget);
      expect(find.text('75%'), findsNWidgets(3)); // the score, side out and cross
      expect(find.text('100%'), findsOneWidget); // only the graph's latest session
      expect(find.text('32 judged over 8 sessions'), findsNWidgets(2));
      expect(find.textContaining('8 sessions · best 100%'), findsOneWidget);
      expect(find.text('Incomplete'), findsNothing);
      // The graph: every session.
      expect(tester.widget<ProgressChart>(find.byType(ProgressChart)).points.length, 8);

      await tester.ensureVisible(find.text('Recent'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Recent'));
      await tester.pumpAndSettle();
      expect(find.text('Recent Average'), findsOneWidget);
      expect(find.text('Overall Average'), findsNothing);
      expect(find.text('Your last 6 sessions'), findsOneWidget);
      expect(find.text('100%'), findsNWidgets(4)); // now the score, side out and cross too
      expect(find.text('75%'), findsNothing);
      expect(find.text('24 judged over 6 sessions'), findsNWidgets(2));
      // The graph too: the latest 6 sessions only, oldest first.
      final recentPoints = tester.widget<ProgressChart>(find.byType(ProgressChart)).points;
      expect(recentPoints.map((p) => p.value), List.filled(6, 1.0));
      expect(recentPoints.first.label, friendlyDate(DateTime(2026, 11, 3)));
      expect(tester.takeException(), isNull);
    });
  });
}
