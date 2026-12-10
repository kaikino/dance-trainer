import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ble/node_client.dart';
import '../models/preset.dart';
import '../models/session_kind.dart';
import '../models/session_score.dart';
import '../store/app_dirs.dart';
import '../store/history.dart';
import '../store/profiles.dart';
import '../store/session_store.dart';
import '../ui/dates.dart';
import '../ui/progress_chart.dart';
import '../ui/style.dart';
import 'summary_screen.dart';

/// One dancer's history across every routine, full runs only (a session
/// ended early is left out altogether): per routine (folded) their
/// average score (overall, or over the latest sessions), their best and worst
/// step types, the score over time, how each step type has gone, and, folded
/// inside, that routine's past sessions, each of which opens its summary again.
class ProfileHistoryScreen extends StatefulWidget {
  const ProfileHistoryScreen({super.key, required this.manager, this.profile});
  final NodeManager manager;

  /// Whose history; null shows every session on the device.
  final Profile? profile;

  @override
  State<ProfileHistoryScreen> createState() => _ProfileHistoryScreenState();
}

class _ProfileHistoryScreenState extends State<ProfileHistoryScreen> {
  List<HistoryEntry>? _entries;
  Map<int, Preset> _presets = const {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    // Full runs only: a session ended early (or drilled from a later bar) is
    // not part of a dancer's history: not listed, averaged or graphed.
    final entries = (await SessionHistory.load(profile: widget.profile)).where((e) => e.complete).toList();
    final presets = <int, Preset>{};
    try {
      final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
      for (final path in manifest.listAssets().where((p) => p.startsWith('assets/presets/') && p.endsWith('.json'))) {
        final p = await Preset.loadAsset(path);
        presets[p.id] = p;
      }
    } catch (_) {
      // No routines readable: the sessions still list, without their summaries.
    }
    if (!mounted) return;
    setState(() {
      _entries = entries;
      _presets = presets;
    });
  }

  /// Opens a past session's summary, rebuilt from its session.json.
  Future<void> _openSummary(HistoryEntry e) async {
    final messenger = ScaffoldMessenger.of(context);
    final preset = _presets[e.presetId];
    if (preset == null || !e.hasDetail) {
      messenger.showSnackBar(const SnackBar(content: Text('This session has no saved summary.')));
      return;
    }
    try {
      final dir = Directory('${(await AppDirs.private()).path}/sessions/${e.sessionId}');
      final json = jsonDecode(await File('${dir.path}/session.json').readAsString()) as Map<String, dynamic>;
      if (!mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => SummaryScreen(
            manager: widget.manager,
            preset: preset,
            kind: e.kind,
            dancer: e.dancer.isEmpty ? (widget.profile?.name ?? 'dancer') : e.dancer,
            recorder: SessionRecorder.reopen(
                dir: dir, session: json, preset: preset, mode: e.kind.nodeMode, nodes: widget.manager),
            score: SessionScore.restore(preset, e.score),
            review: true,
          ),
        ),
      );
      if (mounted) await _load(); // a new run may have been danced from there
    } catch (err) {
      messenger.showSnackBar(SnackBar(content: Text('Could not open the session: $err')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final entries = _entries;
    final name = widget.profile?.name;
    return Scaffold(
      appBar: AppBar(title: Text(name == null ? 'History' : "$name's History")),
      body: entries == null
          ? const Center(child: CircularProgressIndicator())
          : entries.isEmpty
              ? _empty(context)
              : ListView(
                  padding: EdgeInsets.fromLTRB(Space.gutter(context), Space.sm, Space.gutter(context), Space.xl),
                  children: [
                    ContentWidth(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const SectionHeader('Dances', top: 16),
                          for (final group in _byRoutine(entries))
                            _DanceProgress(
                              name: _presets[group.first.presetId]?.name ?? group.first.presetName,
                              entries: group,
                              canOpen: (e) => e.hasDetail && _presets.containsKey(e.presetId),
                              onOpen: _openSummary,
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
    );
  }

  /// Sessions per routine, the most recently danced routine first.
  static List<List<HistoryEntry>> _byRoutine(List<HistoryEntry> newestFirst) {
    final groups = <int, List<HistoryEntry>>{};
    for (final e in newestFirst) {
      groups.putIfAbsent(e.presetId, () => []).add(e);
    }
    return groups.values.toList();
  }

  Widget _empty(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(Space.xxl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.insights_rounded, size: 64, color: theme.colorScheme.outline),
            const SizedBox(height: Space.md),
            Text('No sessions yet', style: theme.textTheme.headlineSmall),
            const SizedBox(height: Space.sm),
            Text('Dance a routine to the end and your scores and progress will show up here.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyLarge?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          ],
        ),
      ),
    );
  }
}

/// One routine, folded: its name, sessions and best in the header. Open: a
/// choice of overall or recent average, that average score, the best and
/// worst step types, the score over time, each step type, and (folded) the
/// routine's sessions.
class _DanceProgress extends StatefulWidget {
  const _DanceProgress({required this.name, required this.entries, required this.canOpen, required this.onOpen});
  final String name;

  /// This routine's sessions (full runs), newest first.
  final List<HistoryEntry> entries;

  /// Whether a session's summary can be shown again, and showing it.
  final bool Function(HistoryEntry) canOpen;
  final void Function(HistoryEntry) onOpen;

  @override
  State<_DanceProgress> createState() => _DanceProgressState();
}

class _DanceProgressState extends State<_DanceProgress> {
  /// Averages over the latest [recentSessionCount] sessions instead of all.
  bool _recent = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final entries = widget.entries;
    final best = SessionHistory.best(entries);
    // What Overall or Recent covers: the average score, the highlights, the
    // graph and each step type.
    final window = averagingWindow(entries, recent: _recent);
    // The graph's sessions, oldest first.
    final graphed = window.reversed.where((e) => e.headline != null).toList();
    final averages = stepAverages(window);
    final highlights = stepHighlights(averages);
    final caption = theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant);
    return Card(
      margin: const EdgeInsets.only(bottom: Space.md),
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        shape: const Border(),
        collapsedShape: const Border(),
        tilePadding: const EdgeInsets.symmetric(horizontal: Space.lg, vertical: Space.xs),
        childrenPadding: const EdgeInsets.fromLTRB(Space.lg, 0, Space.lg, Space.sm),
        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
        title: Text(widget.name, style: theme.textTheme.titleLarge),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: Space.xs),
          child: Wrap(
            spacing: Space.sm,
            runSpacing: Space.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('${entries.length} ${entries.length == 1 ? 'session' : 'sessions'}'
                  '${best == null ? '' : ' · best ${(best * 100).round()}%'}'),
              // A hint that there is news inside.
              if (stepInsights(entries).any((i) => i.kind == StepTrendKind.improved))
                StatusPill(icon: Icons.trending_up_rounded, text: 'Improving', color: scheme.primary),
            ],
          ),
        ),
        children: [
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, label: Text('Overall')),
              ButtonSegment(value: true, label: Text('Recent')),
            ],
            selected: {_recent},
            showSelectedIcon: false,
            onSelectionChanged: (s) => setState(() => _recent = s.first),
          ),
          const SizedBox(height: Space.md),
          _AverageRow(recent: _recent, average: averageScore(window), sessions: window.length, of: entries.length),
          const SizedBox(height: Space.md),
          for (final a in highlights.best) _HighlightRow(average: a, best: true),
          for (final a in highlights.worst) _HighlightRow(average: a, best: false),
          const SectionHeader('Score over time', top: Space.sm),
          if (graphed.isEmpty)
            Text('No scored session yet.', style: caption)
          else ...[
            ProgressChart(
              // A new graph for the other sessions, not the old one's pick carried over.
              key: ValueKey(_recent),
              points: [
                for (final e in graphed) (value: e.headline!, label: friendlyDate(e.date)),
              ],
              firstLabel: friendlyDate(graphed.first.date),
              lastLabel: graphed.length > 1 ? friendlyDate(graphed.last.date) : null,
            ),
            const SizedBox(height: Space.xs),
            Text(
                '${_recent && window.length < entries.length ? 'Your last ${window.length} sessions. ' : ''}'
                'Tap or drag across the graph to see each session.',
                style: caption),
          ],
          if (averages.isNotEmpty) ...[
            const SectionHeader('By step type'),
            for (final a in averages) _StepRow(average: a, sessions: window.reversed.toList(), recent: _recent),
          ],
          const SizedBox(height: Space.sm),
          const Divider(height: 1),
          ExpansionTile(
            shape: const Border(),
            collapsedShape: const Border(),
            tilePadding: EdgeInsets.zero,
            title: Text('Sessions', style: theme.textTheme.titleMedium),
            subtitle: Text('${entries.length} ${entries.length == 1 ? 'session' : 'sessions'}, newest first'),
            children: [
              for (var i = 0; i < entries.length; i++) ...[
                if (i > 0) const Divider(height: 1, indent: 60),
                _SessionRow(
                  entry: entries[i],
                  canOpen: widget.canOpen(entries[i]),
                  onOpen: () => widget.onOpen(entries[i]),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

/// "Overall Average" or "Recent Average", what it covers, and the number.
class _AverageRow extends StatelessWidget {
  const _AverageRow({required this.recent, required this.average, required this.sessions, required this.of});
  final bool recent;
  final double? average;

  /// Sessions averaged, out of [of] for the routine.
  final int sessions, of;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final n = '$sessions ${sessions == 1 ? 'session' : 'sessions'}';
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(recent ? 'Recent Average' : 'Overall Average', style: theme.textTheme.titleMedium),
              Text(sessions < of ? 'Your last $n' : (sessions == 1 ? 'Your only session so far' : 'All $n'),
                  style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
            ],
          ),
        ),
        Text(average == null ? '–' : '${(average! * 100).round()}%', style: theme.textTheme.headlineMedium),
      ],
    );
  }
}

/// One of the routine's best or worst step types: "Your side out is one of
/// your best steps", or "You still need to work on your cross in front" for
/// a worst one that is under [stepGoodEnough].
class _HighlightRow extends StatelessWidget {
  const _HighlightRow({required this.average, required this.best});
  final StepAverage average;
  final bool best;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final needsWork = !best && average.accuracy < stepGoodEnough;
    final color = best ? scheme.primary : (needsWork ? StatusColors.warn(context) : scheme.onSurfaceVariant);
    final step = stepLabel(average.step);
    return Padding(
      padding: const EdgeInsets.only(bottom: Space.sm),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: Space.md, vertical: Space.sm),
        decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: Radii.mdAll),
        child: Row(
          children: [
            Icon(
                best
                    ? Icons.star_rounded
                    : (needsWork ? Icons.fitness_center_rounded : Icons.trending_flat_rounded),
                color: color),
            const SizedBox(width: Space.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                      best
                          ? 'Your $step is one of your best steps'
                          : (needsWork
                              ? 'You still need to work on your $step'
                              : 'Your $step is one of your lowest steps'),
                      style: theme.textTheme.titleMedium),
                  // A score, not a share correct: an off-beat step earns half.
                  Text('Score: ${(average.accuracy * 100).round()}%',
                      style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One step type: its name, how many times it was judged over how many
/// sessions, a sparkline of its accuracy per session and its average, all
/// over the sessions being averaged (every one, or the recent ones).
class _StepRow extends StatelessWidget {
  const _StepRow({required this.average, required this.sessions, required this.recent});
  final StepAverage average;

  /// The sessions being averaged, oldest first.
  final List<HistoryEntry> sessions;
  final bool recent;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final step = average.step;
    final values = [
      for (final e in sessions)
        if (e.byStep[step] case final t? when t.judged > 0) t.credit / t.judged,
    ];
    final pct = '${(average.accuracy * 100).round()}%';
    return Semantics(
      label: '${stepLabel(step)}: $pct ${recent ? 'recent' : 'overall'} average, '
          '${average.judged} judged over ${average.sessions} ${average.sessions == 1 ? 'session' : 'sessions'}',
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: Space.sm),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(stepLabel(step), style: theme.textTheme.titleMedium),
                  Text(
                      '${average.judged} judged over ${average.sessions} '
                      '${average.sessions == 1 ? 'session' : 'sessions'}',
                      style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                ],
              ),
            ),
            if (values.length > 1) ...[Sparkline(values: values), const SizedBox(width: Space.md)],
            SizedBox(
              width: 56,
              child: Text(pct, textAlign: TextAlign.end, style: theme.textTheme.titleMedium),
            ),
          ],
        ),
      ),
    );
  }
}

/// One past session of the routine: when, its score, and whether it was
/// danced to the end; one with a saved summary opens it.
class _SessionRow extends StatelessWidget {
  const _SessionRow({required this.entry, required this.canOpen, required this.onOpen});
  final HistoryEntry entry;
  final bool canOpen;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final e = entry;
    final h = e.headline;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(vertical: Space.xs),
      onTap: canOpen ? onOpen : null,
      leading: CircleAvatar(
        radius: 22,
        backgroundColor: scheme.secondaryContainer,
        foregroundColor: scheme.onSecondaryContainer,
        child: Icon(e.kind.icon),
      ),
      title: Text(friendlyDate(e.date), style: theme.textTheme.titleMedium),
      subtitle: e.complete && canOpen
          ? null
          : Padding(
              padding: const EdgeInsets.only(top: Space.xs),
              child: Wrap(
                spacing: Space.sm,
                runSpacing: Space.xs,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (!e.complete) const StatusPill(icon: Icons.timelapse_rounded, text: 'Incomplete'),
                  if (!canOpen) Text('no summary saved', style: TextStyle(color: scheme.onSurfaceVariant)),
                ],
              ),
            ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            h == null ? '–' : '${(h * 100).round()}%',
            style: theme.textTheme.headlineSmall?.copyWith(
              color: h == null || !e.complete ? scheme.onSurfaceVariant : scheme.onSurface,
            ),
          ),
          if (canOpen) Icon(Icons.chevron_right_rounded, color: scheme.onSurfaceVariant),
        ],
      ),
    );
  }
}
