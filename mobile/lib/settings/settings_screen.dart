import 'package:flutter/material.dart';

import '../core/core_bindings.dart';
import '../core/core_client.dart';
import '../core/core_sync.dart';
import 'theme_choice.dart';
import 'widgets/choice_sheet.dart';

/// What the account and this device let a person change, laid out the
/// way Keep heads its settings: the kit first while it is unsaved, then
/// Display options, then Notes.
///
/// **It decides nothing the core decides.** The menus are the shell's;
/// whether a value is allowed is the core's `OutOfRange`, said here in
/// words with its bounds, and whether a new trash window costs a note
/// is the core's `TrashDueUnder`, asked before every window is written
/// (`mobile/doc/architecture/settings.md`).
///
/// The theme is this device's and goes to [themeChoice], which the app
/// root repaints from; the other two are the account's and go to the
/// core, which is read again after every write.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    required this.core,
    required this.themeChoice,
    required this.onRecoveryKit,
    super.key,
  });

  final CoreClient core;
  final ThemeChoice themeChoice;

  /// Mints and shows the recovery kit over [BuildContext], answering
  /// when its dialog is closed. `auth`'s path, handed in by the
  /// composition root so this slice reaches nothing but the core.
  final Future<void> Function(BuildContext context) onRecoveryKit;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

/// The windows and cadences offered. The shell's menu, not a rule: the
/// core takes any value inside its bounds.
const _trashWindows = [7, 14, 30];
const _snapshotCadences = [2, 5, 10, 30];

class _SettingsScreenState extends State<SettingsScreen> {
  /// The account's settings as the core last answered them, or null
  /// while they have not been read.
  AccountSettings? _account;

  /// Why they could not be read, said above the rows.
  String? _couldNotRead;

  var _busy = false;

  @override
  void initState() {
    super.initState();
    _read();
  }

  Future<void> _read() async {
    try {
      final settings = await widget.core.settings();
      if (!mounted) return;
      setState(() {
        _account = settings.account;
        _couldNotRead = null;
      });
    } on Object {
      if (!mounted) return;
      setState(() => _couldNotRead = _unreadSentence);
    }
  }

  Future<void> _showTheKit() async {
    setState(() => _busy = true);
    await widget.onRecoveryKit(context);
    if (!mounted) return;
    setState(() => _busy = false);
    await _read();
  }

  Future<void> _chooseTheme() async {
    final mode = await showChoiceSheet<ThemeMode>(
      context,
      title: 'Theme',
      choices: ThemeMode.values,
      selected: widget.themeChoice.value,
      labelOf: _themeLabel,
    );
    if (mode == null) return;
    final kept = await widget.themeChoice.choose(mode);
    if (!kept) _say('Your theme could not be kept on this device.');
  }

  Future<void> _chooseTrashWindow() async {
    final days = await showChoiceSheet<int>(
      context,
      title: 'Keep trashed notes for',
      choices: _trashWindows,
      selected: _account?.trashWindowDays,
      labelOf: _daysLabel,
    );
    if (days == null) return;
    await _writing(_daysLabel, () => _writeTrashWindow(days));
  }

  /// Asks the core what [days] would cost before writing it, whichever
  /// way it moves the window: the core counts nothing for a window at
  /// least as long as the one in force, so no comparison is made here.
  Future<void> _writeTrashWindow(int days) async {
    final due = await widget.core.trashDueUnder(days);
    if (due > 0 && !await _confirmShorterWindow(days, due)) return;
    await widget.core.setTrashWindowDays(days);
  }

  Future<bool> _confirmShorterWindow(int days, int due) async {
    if (!mounted) return false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => _ShorterWindow(days: days, due: due),
    );
    return confirmed ?? false;
  }

  Future<void> _chooseSnapshotCadence() async {
    final seconds = await showChoiceSheet<int>(
      context,
      title: 'Keep a version after',
      choices: _snapshotCadences,
      selected: _account?.snapshotCadenceSeconds,
      labelOf: _secondsLabel,
    );
    if (seconds == null) return;
    await _writing(
      _secondsLabel,
      () => widget.core.setSnapshotCadenceSeconds(seconds),
    );
  }

  /// Runs one account write, says a refusal in words, and reads the
  /// settings again whatever happened.
  Future<void> _writing(
    String Function(int value) labelOf,
    Future<void> Function() write,
  ) async {
    setState(() => _busy = true);
    try {
      await write();
    } on CoreRefused catch (refused) {
      _say(_refusalSentence(refused.failure, labelOf));
    } on Object {
      _say(_nothingChanged);
    }
    if (!mounted) return;
    setState(() => _busy = false);
    await _read();
  }

  void _say(String sentence) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(sentence)));
  }

  @override
  Widget build(BuildContext context) {
    final account = _account;
    final couldNotRead = _couldNotRead;
    final enabled = account != null && !_busy;
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        children: [
          if (couldNotRead != null)
            _CouldNotRead(sentence: couldNotRead, onRetry: _read),
          if (account != null && !account.recoveryKitSaved)
            _KitRow(onTap: _busy ? null : _showTheKit),
          const _SectionHeader('Display options'),
          _ThemeRow(choice: widget.themeChoice, onTap: _chooseTheme),
          const _SectionHeader('Notes'),
          _AccountRow(
            icon: Icons.delete_outline,
            title: 'Trash window',
            subtitle: account == null
                ? null
                : 'Trashed notes are deleted for good after '
                      '${_daysLabel(account.trashWindowDays)}',
            enabled: enabled,
            onTap: _chooseTrashWindow,
          ),
          _AccountRow(
            icon: Icons.history,
            title: 'Version snapshots',
            subtitle: account == null
                ? null
                : 'A version is kept after '
                      '${_secondsLabel(account.snapshotCadenceSeconds)} '
                      'of quiet',
            enabled: enabled,
            onTap: _chooseSnapshotCadence,
          ),
        ],
      ),
    );
  }
}

const _unreadSentence = "This account's settings could not be read.";

const _nothingChanged = 'Nothing changed. Try again.';

/// The core's refusal in words. `OutOfRange` carries what the core
/// would have taken, so the sentence names both ends of it.
String _refusalSentence(Failure failure, String Function(int) labelOf) =>
    switch (failure) {
      Failure_OutOfRange(:final value, :final least, :final most) =>
        '${labelOf(value)} is not a setting this account takes: it takes '
            '${labelOf(least)} to ${labelOf(most)}.',
      _ => _nothingChanged,
    };

String _themeLabel(ThemeMode mode) => switch (mode) {
  ThemeMode.system => 'System default',
  ThemeMode.light => 'Light',
  ThemeMode.dark => 'Dark',
};

String _daysLabel(int days) => days == 1 ? '1 day' : '$days days';

String _secondsLabel(int seconds) =>
    seconds == 1 ? '1 second' : '$seconds seconds';

/// The standing nudge: first on the screen while the account has not
/// recorded the kit as saved. It has no dismissal of its own and goes
/// when the core answers saved, which the kit dialog's own save
/// records.
class _KitRow extends StatelessWidget {
  const _KitRow({required this.onTap});

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: Icon(
        Icons.vpn_key_outlined,
        color: Theme.of(context).colorScheme.primary,
      ),
      title: const Text('Save your recovery kit'),
      subtitle: const Text(
        'Not saved yet. It is the only way back onto this account if this '
        'phone is lost.',
      ),
      trailing: const Icon(Icons.chevron_right),
      onTap: onTap,
    );
  }
}

/// One of the account's two rows: disabled until the settings have been
/// read, and while a write is on its way.
class _AccountRow extends StatelessWidget {
  const _AccountRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.enabled,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final subtitle = this.subtitle;
    return ListTile(
      leading: Icon(icon),
      title: Text(title),
      subtitle: subtitle == null ? null : Text(subtitle),
      enabled: enabled,
      onTap: onTap,
    );
  }
}

class _ThemeRow extends StatelessWidget {
  const _ThemeRow({required this.choice, required this.onTap});

  final ThemeChoice choice;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: choice,
      builder: (context, mode, _) => ListTile(
        leading: const Icon(Icons.brightness_6_outlined),
        title: const Text('Theme'),
        subtitle: Text(_themeLabel(mode)),
        onTap: onTap,
      ),
    );
  }
}

/// A section's name, as Keep heads its settings.
class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
      child: Text(
        title,
        style: theme.textTheme.titleSmall?.copyWith(
          color: theme.colorScheme.primary,
        ),
      ),
    );
  }
}

/// The question a window that would cost notes asks first. The count
/// is the core's; nothing here knows which notes they are.
class _ShorterWindow extends StatelessWidget {
  const _ShorterWindow({required this.days, required this.due});

  final int days;
  final int due;

  @override
  Widget build(BuildContext context) {
    final notes = due == 1 ? '1 note has' : '$due notes have';
    return AlertDialog(
      title: const Text('Shorten the trash window?'),
      content: Text(
        '$notes been in the trash longer than ${_daysLabel(days)}. They '
        'will be deleted for good, here and on your other devices.',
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
    );
  }
}

/// What could not be read, and the way to ask again. Never red: the
/// theme row still works.
class _CouldNotRead extends StatelessWidget {
  const _CouldNotRead({required this.sentence, required this.onRetry});

  final String sentence;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: const Icon(Icons.error_outline),
      title: Text(sentence),
      trailing: TextButton(onPressed: onRetry, child: const Text('Try again')),
    );
  }
}
