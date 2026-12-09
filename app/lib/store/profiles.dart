import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'app_dirs.dart';

/// One named dancer. Their sessions carry [id] in session.json
/// ("profile_id"), so scores and history stay theirs.
class Profile {
  const Profile({required this.id, required this.name, required this.created});

  final String id;
  final String name;
  final DateTime created;

  Map<String, Object?> toJson() => {'id': id, 'name': name, 'created_ms': created.millisecondsSinceEpoch};

  static Profile? fromJson(Object? j) {
    if (j is! Map<String, dynamic>) return null;
    final id = j['id'], name = j['name'];
    if (id is! String || name is! String || id.isEmpty || name.trim().isEmpty) return null;
    return Profile(
      id: id,
      name: name.trim(),
      created: DateTime.fromMillisecondsSinceEpoch((j['created_ms'] as num?)?.toInt() ?? 0),
    );
  }

  /// Sessions recorded before profiles existed have no profile id; they
  /// belong to the profile whose name matches the dancer name they were
  /// recorded under.
  bool owns({String? profileId, String? dancer}) =>
      profileId != null ? profileId == id : dancer != null && dancer.trim().toLowerCase() == name.toLowerCase();
}

/// The dancers on this device, kept in `profiles.json` in the app's own
/// folder (beside settings.json), and the one dancing now.
class Profiles {
  static const maxNameLength = 30;

  /// Who is dancing: picked on the home screen. Sessions are recorded under
  /// this profile and history is filtered to it. Null: no profile (tests, or
  /// screens opened directly), so nothing is filtered.
  static final current = ValueNotifier<Profile?>(null);

  static Future<File> _file() async => File('${(await AppDirs.private()).path}/profiles.json');

  /// Every profile, oldest first. An unreadable file reads as none.
  static Future<List<Profile>> load() async {
    try {
      final f = await _file();
      if (!await f.exists()) return [];
      final j = jsonDecode(await f.readAsString());
      final list = j is Map<String, dynamic> ? j['profiles'] : null;
      return [for (final p in list is List ? list : const []) Profile.fromJson(p)].whereType<Profile>().toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> _save(List<Profile> profiles) async {
    await (await _file()).writeAsString(
        const JsonEncoder.withIndent('  ').convert({'profiles': [for (final p in profiles) p.toJson()]}));
  }

  /// Why [name] cannot be used, or null if it can.
  static String? problemWith(String name, Iterable<Profile> existing) {
    final n = name.trim();
    if (n.isEmpty) return 'Enter a name';
    if (n.length > maxNameLength) return 'At most $maxNameLength characters';
    if (existing.any((p) => p.name.toLowerCase() == n.toLowerCase())) return 'There is already a profile called $n';
    return null;
  }

  /// Adds a profile called [name] and returns it. Throws [ArgumentError]
  /// with [problemWith]'s message for a name that cannot be used.
  static Future<Profile> add(String name) async {
    final all = await load();
    final problem = problemWith(name, all);
    if (problem != null) throw ArgumentError(problem);
    final now = DateTime.now();
    final p = Profile(id: 'p${now.microsecondsSinceEpoch}', name: name.trim(), created: now);
    await _save([...all, p]);
    return p;
  }

  /// Removes the profile from the list. Its recorded sessions stay on the
  /// device (they are training data too); they are no longer shown anywhere.
  static Future<void> remove(String id) async {
    await _save([for (final p in await load()) if (p.id != id) p]);
    if (current.value?.id == id) current.value = null;
  }
}
