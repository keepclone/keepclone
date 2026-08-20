import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../domain/client_settings.dart';
import 'settings_cubit.dart';
import 'settings_state.dart';
import 'widgets/choice_sheet.dart';

/// Where the three values that used to be constants are changed.
///
/// Two of them are the account's and ride the settings record, so changing
/// one here changes it on every device; the theme is this installation's and
/// goes nowhere. The screen does not say which is which -- what it shows is
/// the effect, and the boundary is described where it is implemented
/// (`frontend/doc/architecture/settings-and-bootstrap.md`).
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return BlocProvider<SettingsCubit>(
      create: (context) => SettingsCubit(
        settingsService: context.read(),
        devicePreferencesService: context.read(),
        noteService: context.read(),
      ),
      child: const _SettingsView(),
    );
  }
}

class _SettingsView extends StatelessWidget {
  const _SettingsView();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: BlocBuilder<SettingsCubit, SettingsState>(
        builder: (context, state) => ListView(
          children: [
            ListTile(
              leading: const Icon(Icons.brightness_6_outlined),
              title: const Text('Theme'),
              subtitle: Text(_themeLabel(state.themeMode)),
              onTap: () => _pickTheme(context, state.themeMode),
            ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('Trash window'),
              subtitle: Text(
                'Trashed notes are deleted for good after '
                '${_daysLabel(state.trashWindow)}',
              ),
              onTap: () => _pickTrashWindow(context, state.trashWindow),
            ),
            ListTile(
              leading: const Icon(Icons.history),
              title: const Text('Version snapshots'),
              subtitle: Text(
                'A version is kept after '
                '${_secondsLabel(state.snapshotCadence)} of quiet',
              ),
              onTap: () => _pickSnapshotCadence(context, state.snapshotCadence),
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> _pickTheme(BuildContext context, ThemeMode selected) async {
  final cubit = context.read<SettingsCubit>();
  final chosen = await showChoiceSheet<ThemeMode>(
    context,
    title: 'Theme',
    choices: ThemeMode.values,
    selected: selected,
    labelOf: _themeLabel,
  );
  if (chosen == null) return;
  await cubit.setThemeMode(chosen);
}

/// Picks the trash window, asking first when the new one is short enough to
/// have already expired notes that are in the trash now.
///
/// Only the shortening direction can cost anything: lengthening the window
/// gives a trashed note more time, and a note whose time already ran out
/// under the old window is due either way. Cancelling writes nothing at all,
/// so the window is unchanged and no settings record is queued.
Future<void> _pickTrashWindow(BuildContext context, Duration selected) async {
  final cubit = context.read<SettingsCubit>();
  final chosen = await showChoiceSheet<Duration>(
    context,
    title: 'Keep trashed notes for',
    choices: ClientSettings.trashWindowChoices,
    selected: selected,
    labelOf: _daysLabel,
  );
  if (chosen == null) return;

  if (cubit.shortensTrashWindow(chosen)) {
    final due = await cubit.notesDueUnder(chosen);
    if (due > 0) {
      if (!context.mounted) return;
      final confirmed = await _confirmShorterWindow(context, chosen, due);
      if (confirmed != true) return;
    }
  }
  await cubit.setTrashWindow(chosen);
}

Future<bool?> _confirmShorterWindow(
  BuildContext context,
  Duration window,
  int due,
) {
  return showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Shorten the trash window?'),
      content: Text(
        '$due note(s) have been in the trash longer than '
        '${_daysLabel(window)}. Shortening the window makes them due to be '
        'deleted for good, here and on your other devices.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Shorten window'),
        ),
      ],
    ),
  );
}

Future<void> _pickSnapshotCadence(
  BuildContext context,
  Duration selected,
) async {
  final cubit = context.read<SettingsCubit>();
  final chosen = await showChoiceSheet<Duration>(
    context,
    title: 'Keep a version after',
    choices: ClientSettings.snapshotCadenceChoices,
    selected: selected,
    labelOf: _secondsLabel,
  );
  if (chosen == null) return;
  await cubit.setSnapshotCadence(chosen);
}

String _themeLabel(ThemeMode mode) => switch (mode) {
  ThemeMode.system => 'System default',
  ThemeMode.light => 'Light',
  ThemeMode.dark => 'Dark',
};

String _daysLabel(Duration window) => '${window.inDays} days';

String _secondsLabel(Duration cadence) => '${cadence.inSeconds} seconds';
