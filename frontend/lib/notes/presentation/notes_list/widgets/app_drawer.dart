import 'package:flutter/material.dart';

import '../../../../settings/presentation/settings_screen.dart';
import '../../../domain/label_index.dart';
import '../../labels/labels_screen.dart';
import '../../trash/trash_screen.dart';
import '../notes_list_state.dart';

/// The left navigation pane, laid out the way Keep's is: destinations, then
/// the account's labels, then the things you rarely touch.
///
/// Entries that are not built yet are visibly disabled rather than absent,
/// so the shape of the app is legible before every part of it exists.
class AppDrawer extends StatelessWidget {
  const AppDrawer({
    super.key,
    required this.view,
    required this.labelFilterId,
    required this.labelIndex,
    required this.onShowNotes,
    required this.onShowArchive,
    required this.onShowLabel,
  });

  final NotesView view;
  final String? labelFilterId;

  /// The account's labels. Only the active ones are listed: a trashed label
  /// is hidden everywhere until it is restored or deleted for good.
  final LabelIndex labelIndex;

  final VoidCallback onShowNotes;
  final VoidCallback onShowArchive;
  final void Function(String labelId) onShowLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Drawer(
      child: SafeArea(
        child: ListView(
          padding: EdgeInsets.zero,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(28, 20, 16, 12),
              child: Text('keepclone', style: theme.textTheme.titleLarge),
            ),
            _DrawerTile(
              icon: Icons.lightbulb_outline,
              label: 'Notes',
              selected: view == NotesView.active,
              onTap: () {
                Navigator.of(context).pop();
                onShowNotes();
              },
            ),
            const Divider(),
            _LabelsHeader(),
            for (final label in labelIndex.active)
              _DrawerTile(
                icon: Icons.label_outline,
                label: label.name,
                selected: view == NotesView.label && labelFilterId == label.id,
                onTap: () {
                  Navigator.of(context).pop();
                  onShowLabel(label.id);
                },
              ),
            _DrawerTile(
              icon: Icons.add,
              label: 'Create new label',
              selected: false,
              onTap: () {
                Navigator.of(context).pop();
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const LabelsScreen.create(),
                  ),
                );
              },
            ),
            const Divider(),
            _DrawerTile(
              icon: Icons.archive_outlined,
              label: 'Archive',
              selected: view == NotesView.archived,
              onTap: () {
                Navigator.of(context).pop();
                onShowArchive();
              },
            ),
            _DrawerTile(
              icon: Icons.delete_outline,
              label: 'Trash',
              selected: false,
              onTap: () {
                Navigator.of(context).pop();
                Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => const TrashScreen()),
                );
              },
            ),
            _DrawerTile(
              icon: Icons.settings_outlined,
              label: 'Settings',
              selected: false,
              onTap: () {
                Navigator.of(context).pop();
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const SettingsScreen(),
                  ),
                );
              },
            ),
            const _DrawerTile(
              icon: Icons.help_outline,
              label: 'Help & feedback',
              selected: false,
              onTap: null,
            ),
          ],
        ),
      ),
    );
  }
}

/// "Labels" with the edit affordance on the same line, as Keep has it.
class _LabelsHeader extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 8, 8, 0),
      child: Row(
        children: [
          Expanded(
            child: Text(
              'Labels',
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
          TextButton(
            onPressed: () {
              Navigator.of(context).pop();
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const LabelsScreen.edit(),
                ),
              );
            },
            child: const Text('Edit'),
          ),
        ],
      ),
    );
  }
}

/// One drawer destination.
///
/// A null [onTap] renders it disabled, which is how the not-yet-built
/// entries announce themselves instead of failing silently on tap.
class _DrawerTile extends StatelessWidget {
  const _DrawerTile({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: Icon(icon),
      title: Text(label),
      selected: selected,
      enabled: onTap != null,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.horizontal(right: Radius.circular(28)),
      ),
      onTap: onTap,
    );
  }
}
