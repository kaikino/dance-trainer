import 'dart:convert';
import 'dart:io';
import 'dart:math';


import '../ble/protocol.dart';
import '../models/session_kind.dart';
import '../models/session_score.dart';
import 'app_dirs.dart';
import 'profiles.dart';

/// How one step type went in one session: the credit its steps earned
/// ([verdictCredit]: 1 for a correct step, ½ for an off-beat one) out of how
/// many were judged.
typedef StepTally = ({double credit, int judged});

/// One past scored session, read back from the "score" block of its
/// session.json. Capture sessions have no score and are not listed.
class HistoryEntry {
  const HistoryEntry({
    required this.sessionId,
    required this.date,
    required this.presetId,
    required this.presetName,
    required this.kind,
    required this.complete,
    required this.accuracy,
    required this.firstTryAccuracy,
    required this.judged,
    required this.steps,
    required this.bpmMin,
    required this.bpmMax,
    this.profileId,
    this.dancer = '',
    this.bpms = const [],
    this.score = const {},
    this.byStep = const {},
  });

  final String sessionId;
  final DateTime date;
  final int presetId;
  final String presetName;
  final SessionKind kind;

  /// Danced from beat 1 to the end. A run ended early (or a drill from a
  /// later bar) is listed as incomplete and never counts as a best.
  final bool complete;
  final double? accuracy, firstTryAccuracy;
  final int judged, steps;
  final double bpmMin, bpmMax;

  /// Who danced it: the profile ("profile_id"; null before profiles) and
  /// the dancer name the session was recorded under.
  final String? profileId;
  final String dancer;

  /// Tempo of each segment, in order (from "segments").
  final List<double> bpms;

  /// The whole "score" block, for [SessionScore.restore].
  final Map<String, dynamic> score;

  /// Credit out of judged per step type (both feet together), on the same
  /// footing as [headline]: first tries in Practice. Empty for sessions
  /// recorded before per-step results were saved.
  final Map<StepClass, StepTally> byStep;

  /// The full summary can be shown again (per-step results were saved).
  bool get hasDetail => score['results'] is List;

  /// The number the dancer is shown: right first time in Practice (retries
  /// would flatter it), plain accuracy in Performance.
  double? get headline => kind == SessionKind.practice ? firstTryAccuracy : accuracy;

  /// The "score" block written into session.json at the end of a session.
  static Map<String, Object?> summarize(
    SessionScore score, {
    required SessionKind kind,
    required bool complete,
    required List<double> bpms,
  }) =>
      {
        'kind': kind.name,
        'complete': complete,
        'judged': score.judged,
        'steps': score.preset.steps.length,
        'accuracy': score.accuracy,
        'first_try_accuracy': score.firstTryAccuracy,
        'bpm_min': bpms.isEmpty ? score.preset.bpm : bpms.reduce(min),
        'bpm_max': bpms.isEmpty ? score.preset.bpm : bpms.reduce(max),
        'ended_at_ms': DateTime.now().millisecondsSinceEpoch,
        // Per-step results, so the summary can be shown again from History
        // and each step type followed over time.
        ...score.toJson(),
      };

  /// From a whole session.json, or null when it has no usable score.
  static HistoryEntry? fromSession(Map<String, dynamic> j) {
    final s = j['score'];
    if (s is! Map<String, dynamic>) return null;
    final kind = SessionKind.values.where((k) => k.name == s['kind']).firstOrNull;
    if (kind == null || kind == SessionKind.capture) return null;
    final whenMs = (s['ended_at_ms'] as num?) ?? (j['t0_app_ms'] as num?);
    double? d(Object? v) => (v as num?)?.toDouble();
    // The scores as they are worked out now, whatever formula the session was
    // saved under; a session from before per-step results keeps its own.
    final now = rescore(s);
    return HistoryEntry(
      sessionId: j['session_id'] as String? ?? '',
      date: DateTime.fromMillisecondsSinceEpoch(whenMs?.toInt() ?? 0),
      presetId: (j['preset_id'] as num?)?.toInt() ?? -1,
      presetName: j['preset_name'] as String? ?? '',
      kind: kind,
      complete: s['complete'] == true,
      accuracy: now == null ? d(s['accuracy']) : now.accuracy,
      firstTryAccuracy: now == null ? d(s['first_try_accuracy']) : now.firstTry,
      judged: (s['judged'] as num?)?.toInt() ?? 0,
      steps: (s['steps'] as num?)?.toInt() ?? 0,
      bpmMin: d(s['bpm_min']) ?? 0,
      bpmMax: d(s['bpm_max']) ?? 0,
      profileId: j['profile_id'] as String?,
      dancer: j['dancer'] as String? ?? '',
      bpms: [
        for (final g in (j['segments'] as List?) ?? const [])
          if (g is Map && g['bpm'] is num) (g['bpm'] as num).toDouble(),
      ],
      score: s,
      byStep: tallyByStep(s, practice: kind == SessionKind.practice),
    );
  }

  /// A score block's scores worked out again from its "results" rows (see
  /// [SessionScore.toJson]) as the app grades and scores now ([savedResult],
  /// [scoreOf]): sessions saved when only correct steps counted, or under a
  /// narrower timing window, are scored like new ones. Null when the block
  /// has no rows (saved before per-step results were), so its stored numbers
  /// are all there is.
  static ({double? accuracy, double? firstTry})? rescore(Map<String, dynamic> score) {
    final rows = score['results'];
    if (rows is! List) return null;
    final latest = <Verdict>[], first = <Verdict>[];
    for (final r in rows) {
      final row = savedResult(r);
      if (row == null) continue;
      latest.add(row.verdict);
      if (row.first case final f?) first.add(f);
    }
    return (accuracy: scoreOf(latest), firstTry: scoreOf(first));
  }

  /// Credit out of judged per expected step type, from a score block's
  /// "results" rows (see [SessionScore.toJson]). In Practice the first-try
  /// verdict counts, as in the headline. Graded as the app grades now
  /// ([savedResult]).
  static Map<StepClass, StepTally> tallyByStep(Map<String, dynamic> score, {required bool practice}) {
    final out = <StepClass, StepTally>{};
    for (final r in (score['results'] as List?) ?? const []) {
      final row = savedResult(r);
      if (row == null || (r as List).length < 6) continue;
      final expected = r[5];
      if (expected is! int || expected <= 0 || expected >= StepClass.values.length) continue;
      final verdict = practice ? (row.first ?? row.verdict) : row.verdict;
      if (verdict == Verdict.unjudged) continue;
      final step = StepClass.values[expected];
      final t = out[step] ?? (credit: 0.0, judged: 0);
      out[step] = (credit: t.credit + verdictCredit(verdict), judged: t.judged + 1);
    }
    return out;
  }
}

/// A step type that has clearly changed, or clearly not yet, for one dancer
/// on one routine.
enum StepTrendKind { improved, needsWork }

typedef StepInsight = ({StepClass step, StepTrendKind kind, double before, double now});

/// What to tell a dancer about each step type of one routine, from their
/// sessions of it. Only step types that meet a rule are returned; most of
/// the time that is few or none.
///
/// The sessions that danced a step type are split in time: the earliest
/// half and the most recent half (the middle session of an odd count is in
/// neither). Credit and judged steps are pooled within each half.
/// - improved: the recent half is at least [minGain] better than the
///   earliest half.
/// - needsWork: not improved, and the recent half is still under [goodEnough].
/// Both need at least two sessions with the step and [minSteps] judged steps
/// in each half, so one stray step never decides it.
List<StepInsight> stepInsights(
  Iterable<HistoryEntry> entries, {
  double minGain = 0.10,
  double goodEnough = 0.70,
  int minSteps = 4,
}) {
  final oldestFirst = entries.toList()..sort((a, b) => a.date.compareTo(b.date));
  final steps = {for (final e in oldestFirst) ...e.byStep.keys};
  final out = <StepInsight>[];
  for (final step in steps) {
    final tallies = [for (final e in oldestFirst) if (e.byStep[step] case final t? when t.judged > 0) t];
    if (tallies.length < 2) continue;
    final k = tallies.length ~/ 2;
    StepTally pool(Iterable<StepTally> ts) =>
        ts.fold<StepTally>((credit: 0.0, judged: 0), (a, t) => (credit: a.credit + t.credit, judged: a.judged + t.judged));
    final early = pool(tallies.take(k)), recent = pool(tallies.skip(tallies.length - k));
    if (early.judged < minSteps || recent.judged < minSteps) continue;
    final before = early.credit / early.judged, now = recent.credit / recent.judged;
    if (now - before >= minGain - 1e-9) {
      out.add((step: step, kind: StepTrendKind.improved, before: before, now: now));
    } else if (now < goodEnough) {
      out.add((step: step, kind: StepTrendKind.needsWork, before: before, now: now));
    }
  }
  // Good news first, then the steps that need the most work.
  return out
    ..sort((a, b) => a.kind != b.kind ? a.kind.index.compareTo(b.kind.index) : (b.now - b.before).compareTo(a.now - a.before));
}

/// How many of a routine's latest sessions its "Recent Average" covers.
const recentSessionCount = 6;

/// The sessions an average is taken over, from one routine's sessions newest
/// first: all of them, or with [recent] the latest [recentSessionCount] (all
/// of them when there are no more than that).
List<HistoryEntry> averagingWindow(List<HistoryEntry> newestFirst, {required bool recent}) =>
    recent ? newestFirst.take(recentSessionCount).toList() : newestFirst;

/// The mean of the sessions' scores ([HistoryEntry.headline]); sessions
/// without one are left out. Null when none has a score.
double? averageScore(Iterable<HistoryEntry> entries) {
  final scores = [for (final e in entries) if (e.headline case final h?) h];
  return scores.isEmpty ? null : scores.reduce((a, b) => a + b) / scores.length;
}

/// One step type over a set of sessions: every judged step pooled (the
/// credit they earned, as in [StepTally]), and how many of the sessions had
/// it.
typedef StepAverage = ({StepClass step, double credit, int judged, int sessions});

extension StepAverageX on StepAverage {
  /// The step type's score: scored as a session is ([scoreOf]).
  double get accuracy => credit / judged;
}

/// Each step type judged in [entries], in the step types' own order.
List<StepAverage> stepAverages(Iterable<HistoryEntry> entries) {
  final out = <StepClass, StepAverage>{};
  for (final e in entries) {
    for (final MapEntry(key: step, value: t) in e.byStep.entries) {
      if (t.judged <= 0) continue;
      final a = out[step] ?? (step: step, credit: 0.0, judged: 0, sessions: 0);
      out[step] = (step: step, credit: a.credit + t.credit, judged: a.judged + t.judged, sessions: a.sessions + 1);
    }
  }
  return out.values.toList()..sort((a, b) => a.step.index.compareTo(b.step.index));
}

/// Below this a step type still needs work ([stepInsights] uses the same).
const stepGoodEnough = 0.70;

/// The step types to point out: the [count] most accurate ([best], the best
/// first) and the [count] least accurate ([worst], the worst first). No step
/// type is in both: with fewer than 2 × [count] step types the best take the
/// upper half (and the middle one of an odd number). Equal accuracy keeps
/// the step types' own order.
({List<StepAverage> best, List<StepAverage> worst}) stepHighlights(List<StepAverage> averages, {int count = 2}) {
  final ranked = [...averages]..sort((a, b) {
      final c = b.accuracy.compareTo(a.accuracy);
      return c != 0 ? c : a.step.index.compareTo(b.step.index);
    });
  final nBest = min(count, (ranked.length + 1) ~/ 2), nWorst = min(count, ranked.length ~/ 2);
  return (best: ranked.take(nBest).toList(), worst: ranked.reversed.take(nWorst).toList());
}

/// Past sessions from the app's documents folder (sessions/<id>/session.json).
class SessionHistory {
  /// Scored sessions, newest first: of one routine with [presetId], and of
  /// one dancer: [profile], by default the profile dancing now
  /// ([Profiles.current]); with no profile, everyone's.
  static Future<List<HistoryEntry>> load({int? presetId, Profile? profile}) async {
    profile ??= Profiles.current.value;
    final dir = Directory('${(await AppDirs.private()).path}/sessions');
    if (!await dir.exists()) return [];
    final out = <HistoryEntry>[];
    await for (final d in dir.list()) {
      if (d is! Directory) continue;
      try {
        final f = File('${d.path}/session.json');
        if (!await f.exists()) continue;
        final e = HistoryEntry.fromSession(jsonDecode(await f.readAsString()) as Map<String, dynamic>);
        if (e == null || (presetId != null && e.presetId != presetId)) continue;
        if (profile != null && !profile.owns(profileId: e.profileId, dancer: e.dancer)) continue;
        out.add(e);
      } catch (_) {
        // A half-written or foreign file: skip it.
      }
    }
    return out..sort((a, b) => b.date.compareTo(a.date));
  }

  /// Best headline score over complete runs, or null if there is none.
  static double? best(Iterable<HistoryEntry> entries) => entries
      .where((e) => e.complete && e.headline != null)
      .map((e) => e.headline!)
      .fold<double?>(null, (a, b) => a == null || b > a ? b : a);

  /// Best per routine id, complete runs only.
  static Map<int, double> bestByPreset(Iterable<HistoryEntry> entries) {
    final out = <int, double>{};
    for (final e in entries) {
      final h = e.headline;
      if (!e.complete || h == null) continue;
      if (h > (out[e.presetId] ?? -1)) out[e.presetId] = h;
    }
    return out;
  }

  /// The latest complete run of the same routine and kind before [sessionId]
  /// (entries newest first, as [load] returns them).
  static HistoryEntry? previous(List<HistoryEntry> entries,
      {required int presetId, required SessionKind kind, required String sessionId}) {
    final i = entries.indexWhere((e) => e.sessionId == sessionId);
    return entries
        .skip(i < 0 ? 0 : i + 1)
        .where((e) => e.presetId == presetId && e.kind == kind && e.complete && e.headline != null)
        .firstOrNull;
  }
}
