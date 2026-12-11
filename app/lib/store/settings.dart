import 'dart:convert';
import 'dart:io';

import 'app_dirs.dart';

/// Per-device settings, kept in `settings.json` in the app's documents folder.
class AppSettings {
  /// Time from asking the player to start to the sound leaving the speaker,
  /// in ms. Every device differs (often 100–300 ms on Android), so the chart
  /// and the nodes' t0 are shifted by this. Measured with the tap test.
  static int audioDelayMs = 150;
  static bool audioDelayMeasured = false;

  /// The "How to wear" cards have been seen (they open by themselves once).
  static bool onboardingSeen = false;

  /// The routine screen as it was last left: routine id, mode name, and the
  /// tempo per mode name (Practice starts slower).
  static int? lastPresetId;
  static String? lastKind;
  static Map<String, double> tempoByKind = {};

  /// The song select plays the routine in the middle (off: silent browsing).
  static bool musicPreview = true;

  /// Correct for a node whose clock runs fast or slow (NodeClient.clockRate):
  /// it is sent a tempo that fits its clock, and its steps are timed on the
  /// app's. Off: every node is taken to keep the app's time exactly, as before.
  static bool clockCompensation = true;

  /// The last clock rate measured per node ('L', 'R'), in parts per million
  /// fast. It belongs to the board's oscillator, so it serves a session that
  /// starts before a new measurement is possible.
  static Map<String, double> clockRatePpm = {};

  static Future<File> _file() async => File('${(await AppDirs.private()).path}/settings.json');

  static Future<void> load() async {
    try {
      final j = jsonDecode(await (await _file()).readAsString()) as Map<String, dynamic>;
      audioDelayMs = j['audio_delay_ms'] as int? ?? audioDelayMs;
      audioDelayMeasured = j['audio_delay_measured'] as bool? ?? false;
      onboardingSeen = j['onboarding_seen'] as bool? ?? false;
      lastPresetId = j['last_preset_id'] as int?;
      lastKind = j['last_kind'] as String?;
      musicPreview = j['music_preview'] as bool? ?? true;
      clockCompensation = j['clock_compensation'] as bool? ?? true;
      clockRatePpm = {
        for (final e in ((j['clock_rate_ppm'] as Map<String, dynamic>?) ?? const {}).entries)
          if (e.value is num) e.key: (e.value as num).toDouble(),
      };
      tempoByKind = {
        for (final e in ((j['tempo_by_kind'] as Map<String, dynamic>?) ?? const {}).entries)
          if (e.value is num) e.key: (e.value as num).toDouble(),
      };
    } catch (_) {
      // First run, or an unreadable file: keep the defaults.
    }
  }

  static Future<void> save() async {
    await (await _file()).writeAsString(jsonEncode({
      'audio_delay_ms': audioDelayMs,
      'audio_delay_measured': audioDelayMeasured,
      'onboarding_seen': onboardingSeen,
      'last_preset_id': lastPresetId,
      'last_kind': lastKind,
      'tempo_by_kind': tempoByKind,
      'music_preview': musicPreview,
      'clock_compensation': clockCompensation,
      'clock_rate_ppm': clockRatePpm,
    }));
  }
}
