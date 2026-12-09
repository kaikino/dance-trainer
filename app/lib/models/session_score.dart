import '../ble/protocol.dart';
import 'preset.dart';

/// What happened to one incoming step event.
enum EventFate {
  /// Same or older seq than one already seen from this node since the last start.
  duplicate,

  /// A strike with nothing scheduled (expected class none). Never a chart step.
  extra,

  /// Judged, but no scheduled step in the current segment is near it (for
  /// example a step before the bar a practice rewind restarted from).
  unmatched,

  /// Matched to a scheduled step; [ScoredEvent.step] says which.
  step,
}

typedef ScoredEvent = ({EventFate fate, int? step});

/// Mistakes for one foot and step class, with a count per kind of mistake.
typedef MistakeGroup = ({
  Role foot,
  StepClass step,
  int count,
  Map<Verdict, int> byVerdict,

  /// For wrong steps: what was danced instead, and how often.
  Map<StepClass, int> didInstead,

  /// Index into [Preset.steps] of the first step in the group.
  int first,
});


/// Scores a session from the nodes' step events: one result per scheduled
/// step, where a later verdict for a step replaces an earlier one (a practice
/// retry, or a node that reports missed and then correct).
///
/// Events are placed in beats after beat 1 of the routine, so the score does
/// not depend on the tempo (Practice can slow down mid-session) and the
/// caller owns the clock maths (node offset, t0).
class SessionScore {
  SessionScore(this.preset);

  /// A finished session's score rebuilt from [toJson]'s output (the
  /// "results" part of session.json's score block), so a past session's
  /// summary can be shown again. Entries that do not fit [preset] are skipped.
  factory SessionScore.restore(Preset preset, Map<String, dynamic> score) {
    final s = SessionScore(preset);
    T? at<T>(List<T> values, Object? i) => i is int && i >= 0 && i < values.length ? values[i] : null;
    for (final r in (score['results'] as List?) ?? const []) {
      if (r is! List || r.length < 5) continue;
      final i = r[0];
      final v = at(Verdict.values, r[1]);
      final did = at(StepClass.values, r[2]) ?? StepClass.none;
      if (i is! int || i < 0 || i >= preset.steps.length || v == null) continue;
      final e = StepEvent(0, 0, did, 0, preset.steps[i].nodeClass, (r[3] as num?)?.toInt() ?? 0, v);
      s.latest[i] = e;
      s._counts.update(v, (n) => n + 1, ifAbsent: () => 1);
      s.shown[i] = v;
      if (at(Verdict.values, r[4]) case final first?) s.firstTry[i] = first;
    }
    s.extras = (score['extras'] as num?)?.toInt() ?? 0;
    for (final MapEntry(:key, :value) in ((score['rewinds_by_bar'] as Map?) ?? const {}).entries) {
      final bar = int.tryParse('$key');
      if (bar != null && value is num) s.rewindsByBar[bar] = value.toInt();
    }
    return s;
  }

  /// Per-step results for session.json, enough for [SessionScore.restore]:
  /// "results" is one row per scheduled step that got a verdict,
  /// [step index, verdict, step danced, timing error ms, first-try verdict
  /// (-1 if none), step expected as the node judges it], with enum indices
  /// from ble/protocol.dart.
  Map<String, Object?> toJson() => {
        'results': [
          for (final i in latest.keys.toList()..sort())
            [
              i,
              latest[i]!.verdict.index,
              latest[i]!.stepClass.index,
              latest[i]!.timingErrMs,
              firstTry[i]?.index ?? -1,
              preset.steps[i].nodeClass.index, // as judged: a turn, not the preset's forward
            ],
        ],
        'rewinds_by_bar': {for (final e in rewindsByBar.entries) '${e.key}': e.value},
        'extras': extras,
      };

  final Preset preset;

  /// Latest event per step index into [Preset.steps].
  final latest = <int, StepEvent>{};

  /// The verdict each step got on its first attempt: before any rewind or
  /// restart replayed it.
  final firstTry = <int, Verdict>{};
  final _replayed = <int>{};

  /// What the chart shows: verdicts from the current attempt only, so steps a
  /// rewind is about to replay go back to pending.
  final shown = <int, Verdict>{};

  int extras = 0;

  /// Practice rewinds to each bar.
  final rewindsByBar = <int, int>{};
  int get rewinds => rewindsByBar.values.fold(0, (a, b) => a + b);

  /// Steps before this beat are not being judged in the current segment.
  double fromBeat = 1;

  final _lastSeq = <Role, int>{};

  /// A new segment begins (nodes restarted). Seq counters restart on the
  /// nodes, and steps from [fromBeat] on are pending again on the chart.
  void restart({double fromBeat = 1}) {
    this.fromBeat = fromBeat;
    _lastSeq.clear();
    _replayed.addAll(latest.keys.where((i) => preset.steps[i].beat >= fromBeat));
    shown.removeWhere((i, _) => preset.steps[i].beat >= fromBeat);
  }

  /// Rewind to [beat] (a bar start): same as [restart], counted as a retry of that bar.
  void rewind(double beat) {
    rewindsByBar.update(barOf(beat, preset.beatsPerBar), (n) => n + 1, ifAbsent: () => 1);
    restart(fromBeat: beat);
  }

  /// A node came back (it may have rebooted): its seq counter starts over.
  void forgetSeq(Role foot) => _lastSeq.remove(foot);

  /// Running count per verdict over [latest], kept as events arrive.
  final _counts = <Verdict, int>{};

  int count(Verdict v) => _counts[v] ?? 0;

  /// Steps with a verdict (correct or a mistake).
  int get judged => latest.length - count(Verdict.unjudged);

  /// Share of judged steps that were correct, or null before any.
  double? get accuracy => judged == 0 ? null : count(Verdict.correct) / judged;

  /// Share of judged steps that were correct the first time they were danced.
  /// In Practice this is the honest number: [accuracy] counts the retries.
  double? get firstTryAccuracy {
    final judgedFirst = firstTry.values.where((v) => v != Verdict.unjudged);
    if (judgedFirst.isEmpty) return null;
    return judgedFirst.where((v) => v == Verdict.correct).length / judgedFirst.length;
  }

  /// The bar that took the most tries (rewinds + 1), or null with no rewinds.
  ({int bar, int tries})? get hardestBar {
    if (rewindsByBar.isEmpty) return null;
    final e = rewindsByBar.entries.reduce((a, b) => b.value > a.value || (b.value == a.value && b.key < a.key) ? b : a);
    return (bar: e.key, tries: e.value + 1);
  }

  /// Mean timing error over correct and off-beat steps, ms (+ = late).
  double? get meanTimingMs {
    final timed = latest.values.where((e) => e.verdict == Verdict.correct || e.verdict == Verdict.offBeat);
    if (timed.isEmpty) return null;
    return timed.map((e) => e.timingErrMs).reduce((a, b) => a + b) / timed.length;
  }

  /// Mistakes grouped by foot and scheduled step, worst first. Ties go to the
  /// group that came first in the routine, so the pick is stable.
  List<MistakeGroup> mistakesByStep() {
    final groups = <(Role, StepClass), MistakeGroup>{};
    final indices = latest.keys.toList()..sort();
    for (final i in indices) {
      final v = latest[i]!.verdict;
      if (v == Verdict.correct || v == Verdict.unjudged) continue;
      final s = preset.steps[i];
      final key = (s.foot, s.nodeClass); // as judged: a turn, not the preset's forward
      final g = groups[key];
      final did = latest[i]!.stepClass;
      groups[key] = (
        foot: s.foot,
        step: s.nodeClass,
        count: (g?.count ?? 0) + 1,
        byVerdict: {...?g?.byVerdict, v: (g?.byVerdict[v] ?? 0) + 1},
        didInstead: v == Verdict.wrongStep && did != StepClass.none && did != s.nodeClass
            ? {...?g?.didInstead, did: (g?.didInstead[did] ?? 0) + 1}
            : {...?g?.didInstead},
        first: g?.first ?? i,
      );
    }
    return groups.values.toList()
      ..sort((a, b) {
        final c = b.count.compareTo(a.count);
        return c != 0 ? c : a.first.compareTo(b.first);
      });
  }

  /// How far from a step's beat an event is still taken as that step.
  static const nearWithin = 0.75;

  /// Nearest scheduled step for [foot] in the current segment within [within] beats.
  int? stepAt(Role foot, double beat, {double within = nearWithin}) =>
      preset.nearestStep(foot, beat, within: within, fromBeat: fromBeat);

  /// A judged event is matched to its step within this much of the step's
  /// time: only the node's rounding of the timing error and clock jitter.
  static const judgedSlackMs = 40.0;

  /// Scores one event from [foot] whose strike was [strikeMs] after beat 1
  /// of the current segment, at [beatMs] per beat.
  ///
  /// A judged event is placed at the step the node judged it against (the
  /// strike minus its timing error), not at the strike: a stray tap just
  /// after a step is judged by the node against the next step, and must not
  /// overwrite the step just danced. Other events go to the nearest step.
  ScoredEvent addStrike(Role foot, StepEvent e, {required double strikeMs, required double beatMs}) {
    if (e.expectedClass == StepClass.none) return add(foot, e, 1 + strikeMs / beatMs);
    return add(foot, e, 1 + (strikeMs - e.timingErrMs) / beatMs, within: judgedSlackMs / beatMs);
  }

  /// Scores one event from [foot] that belongs to the step nearest [beat]
  /// (fractional), at most [within] beats away. The caller places a judged
  /// event at the step the node judged it against (see DanceSession).
  ScoredEvent add(Role foot, StepEvent e, double beat, {double within = nearWithin}) {
    final last = _lastSeq[foot];
    // u16 counter: newer means 1..32767 ahead, modulo 2^16.
    if (last != null) {
      final ahead = (e.seq - last) & 0xffff;
      if (ahead == 0 || ahead >= 0x8000) return (fate: EventFate.duplicate, step: null);
    }
    _lastSeq[foot] = e.seq;

    if (e.verdict == Verdict.extra || e.expectedClass == StepClass.none) {
      extras++;
      return (fate: EventFate.extra, step: null);
    }
    final i = stepAt(foot, beat, within: within);
    if (i == null) return (fate: EventFate.unmatched, step: null);
    if (latest[i] case final old?) _counts.update(old.verdict, (n) => n - 1);
    latest[i] = e;
    _counts.update(e.verdict, (n) => n + 1, ifAbsent: () => 1);
    shown[i] = e.verdict;
    if (!_replayed.contains(i)) firstTry[i] = e.verdict;
    return (fate: EventFate.step, step: i);
  }
}

/// What Practice does after a mistake.
enum PracticeAction {
  /// Note it and keep dancing.
  carryOn,

  /// Stop and go back to the start of the bar.
  rewind,

  /// This bar has failed [PracticeCoach.maxTries] times running: offer to slow
  /// down or move on, instead of looping on it.
  offerChoice,
}

/// Practice mode's rule for mistakes.
///
/// - A wrong or missed step rewinds to the start of its bar.
/// - An off-beat step does not: the step itself was right, and stopping for
///   timing alone made dancers loop on one bar. The chart still flashes it and
///   the summary counts it.
/// - After [maxTries] failed tries running on the same bar, the dancer is
///   offered "Slow down" (try again at a lower tempo, tries start over) or
///   "Keep going" (move past the bar; it is not rewound again).
class PracticeCoach {
  PracticeCoach({this.beatsPerBar = 4});
  static const maxTries = 3;
  final int beatsPerBar;

  int? _bar;
  int _fails = 0;
  final _passedOver = <int>{};

  /// The bar being drilled and the try about to start on it (1-based).
  int? get bar => _bar;
  int get nextTry => _fails + 1;

  PracticeAction onMistake(Verdict v, double beat) {
    if (v != Verdict.wrongStep && v != Verdict.missed) return PracticeAction.carryOn;
    final bar = barOf(beat, beatsPerBar);
    if (_passedOver.contains(bar)) return PracticeAction.carryOn;
    if (bar != _bar) {
      _bar = bar;
      _fails = 0;
    }
    _fails++;
    return _fails >= maxTries ? PracticeAction.offerChoice : PracticeAction.rewind;
  }

  /// Slow down: the bar gets [maxTries] fresh tries at the new tempo.
  void slowDown() => _fails = 0;

  /// Keep going: move past the bar and do not rewind it again.
  void keepGoing() {
    if (_bar case final b?) _passedOver.add(b);
    _bar = null;
    _fails = 0;
  }
}
