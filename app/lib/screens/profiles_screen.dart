import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ble/node_client.dart';
import '../store/profiles.dart';
import '../ui/style.dart';
import 'connect_screen.dart';

/// Home: who is dancing. The profiles in the middle of the screen by name,
/// and a + to add one. Picking a profile opens the connect screen; every
/// session from there on is recorded under it.
class ProfilesScreen extends StatefulWidget {
  const ProfilesScreen({super.key, required this.manager});
  final NodeManager manager;

  @override
  State<ProfilesScreen> createState() => _ProfilesScreenState();
}

class _ProfilesScreenState extends State<ProfilesScreen> {
  List<Profile>? _profiles;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final p = await Profiles.load();
    if (mounted) setState(() => _profiles = p);
  }

  Future<void> _open(Profile p) async {
    Profiles.current.value = p;
    await Navigator.push(context, ConnectScreen.route(widget.manager));
    if (mounted) await _load();
  }

  Future<void> _add() async {
    final name = await showDialog<String>(
      context: context,
      builder: (_) => _NewProfileDialog(existing: _profiles ?? const []),
    );
    if (name == null || !mounted) return;
    try {
      final p = await Profiles.add(name);
      await _load();
      if (mounted) await _open(p);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e is ArgumentError ? '${e.message}' : 'Could not add the profile: $e')));
    }
  }

  Future<void> _remove(Profile p) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Remove ${p.name}?'),
        content: const Text('The profile is removed from this list. '
            'Its recorded sessions stay on the device but are no longer shown in History.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Keep')),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (yes != true) return;
    await Profiles.remove(p.id);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final profiles = _profiles;
    return Scaffold(
      appBar: AppBar(title: const Text('Dance Trainer')),
      body: profiles == null
          ? const Center(child: CircularProgressIndicator())
          : Center(
              child: SingleChildScrollView(
                padding: EdgeInsets.all(Space.gutter(context)),
                child: ContentWidth(
                  maxWidth: 900,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(profiles.isEmpty ? 'Add yourself to start' : "Who's dancing?",
                          textAlign: TextAlign.center, style: theme.textTheme.headlineMedium),
                      const SizedBox(height: Space.sm),
                      Text(
                        profiles.isEmpty
                            ? 'Each dancer gets a profile that keeps their scores and progress.'
                            : 'Pick your profile, or add a new one. Press and hold a profile to remove it.',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodyLarge?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                      ),
                      const SizedBox(height: Space.xxl),
                      Wrap(
                        alignment: WrapAlignment.center,
                        spacing: Space.lg,
                        runSpacing: Space.lg,
                        children: [
                          for (final p in profiles)
                            _ProfileTile(profile: p, onTap: () => _open(p), onLongPress: () => _remove(p)),
                          _AddTile(onTap: _add),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
    );
  }
}

const _tileWidth = 148.0, _avatar = 88.0;

/// A profile: a round initial and the name under it.
class _ProfileTile extends StatelessWidget {
  const _ProfileTile({required this.profile, required this.onTap, required this.onLongPress});
  final Profile profile;
  final VoidCallback onTap, onLongPress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final initial = profile.name.characters.first.toUpperCase();
    return Semantics(
      button: true,
      label: 'Profile ${profile.name}',
      excludeSemantics: true,
      child: SizedBox(
        width: _tileWidth,
        child: Card(
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            onLongPress: onLongPress,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: Space.md, vertical: Space.xl),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: _avatar,
                    height: _avatar,
                    alignment: Alignment.center,
                    decoration: const BoxDecoration(color: Stage.tape, shape: BoxShape.circle),
                    child: Text(initial,
                        style: theme.textTheme.display.copyWith(color: Stage.onTape, fontSize: 40, height: 1)),
                  ),
                  const SizedBox(height: Space.md),
                  Text(profile.name,
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The + that adds a profile, the same size as a profile.
class _AddTile extends StatelessWidget {
  const _AddTile({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      button: true,
      label: 'Add a profile',
      excludeSemantics: true,
      child: SizedBox(
        width: _tileWidth,
        child: Card(
          color: Colors.transparent,
          shape: const RoundedRectangleBorder(
            borderRadius: Radii.lgAll,
            side: BorderSide(color: Stage.line, width: 1.5),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: Space.md, vertical: Space.xl),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: _avatar,
                    height: _avatar,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: theme.colorScheme.outline, width: 2),
                    ),
                    child: Icon(Icons.add_rounded, size: 44, color: theme.colorScheme.onSurface),
                  ),
                  const SizedBox(height: Space.md),
                  Text('New profile',
                      style: theme.textTheme.titleMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Asks for the new dancer's name; pops it, or null on Cancel.
class _NewProfileDialog extends StatefulWidget {
  const _NewProfileDialog({required this.existing});
  final List<Profile> existing;

  @override
  State<_NewProfileDialog> createState() => _NewProfileDialogState();
}

class _NewProfileDialogState extends State<_NewProfileDialog> {
  final _name = TextEditingController();

  /// Shown once the user has typed or tried to add, not on an empty field.
  bool _touched = false;

  String? get _problem => Profiles.problemWith(_name.text, widget.existing);

  void _submit() {
    if (_problem != null) {
      setState(() => _touched = true);
      return;
    }
    Navigator.pop(context, _name.text.trim());
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('New profile'),
      content: TextField(
        controller: _name,
        autofocus: true,
        textCapitalization: TextCapitalization.words,
        textInputAction: TextInputAction.done,
        inputFormatters: [LengthLimitingTextInputFormatter(Profiles.maxNameLength)],
        decoration: InputDecoration(labelText: 'Name', errorText: _touched ? _problem : null),
        onChanged: (_) => setState(() => _touched = true),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _submit, child: const Text('Add')),
      ],
    );
  }
}
