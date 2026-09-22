import 'dart:async';

import 'package:flutter/material.dart';

import '../../editor/widgets/say_why_disabled.dart';

/// The left navigation pane, laid out the way Keep's is: destinations,
/// then the account's labels, then the things you rarely touch.
///
/// **Drawn whole, with the entries that are not built yet saying so.**
/// The shape of the app is legible on a handset before every part of it
/// exists, and the sibling units that fill these in change one tile
/// each rather than re-laying the drawer out: `F118` the Archive and
/// the label filters, `F120` Labels and Trash, `F121` Settings.
class NotesDrawer extends StatelessWidget {
  const NotesDrawer({super.key, required this.onAccount});

  /// The one live destination besides the notes themselves.
  final VoidCallback onAccount;

  @override
  Widget build(BuildContext context) {
    return Drawer(
      child: SafeArea(
        child: ListView(
          padding: EdgeInsets.zero,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(28, 20, 16, 12),
              child: Text(
                'keepclone',
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
            _DrawerTile(
              icon: Icons.lightbulb_outline,
              label: 'Notes',
              selected: true,
              onTap: () => Navigator.of(context).pop(),
            ),
            const Divider(),
            const _NotBuiltYet(icon: Icons.label_outline, label: 'Labels'),
            const _NotBuiltYet(icon: Icons.add, label: 'Create new label'),
            const Divider(),
            const _NotBuiltYet(icon: Icons.archive_outlined, label: 'Archive'),
            const _NotBuiltYet(icon: Icons.delete_outline, label: 'Trash'),
            const _NotBuiltYet(
              icon: Icons.settings_outlined,
              label: 'Settings',
            ),
            const _NotBuiltYet(
              icon: Icons.help_outline,
              label: 'Help & feedback',
            ),
            const Divider(),
            _DrawerTile(
              icon: Icons.person_outline,
              label: 'Account',
              selected: false,
              onTap: () {
                final navigator = Navigator.of(context);
                navigator.pop();
                onAccount();
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// A destination a sibling unit fills in, which answers a tap by saying
/// so rather than doing nothing.
class _NotBuiltYet extends StatelessWidget {
  const _NotBuiltYet({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return _DrawerTile(
      icon: icon,
      label: label,
      selected: false,
      onTap: () {
        // The navigator's own context rather than this tile's: the tile
        // is on its way out of the tree as the drawer closes, and the
        // dialog outlives it.
        final navigator = Navigator.of(context);
        navigator.pop();
        unawaited(sayItIsNotBuiltYet(navigator.context, label));
      },
    );
  }
}

/// One drawer destination.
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
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: Icon(icon),
      title: Text(label),
      selected: selected,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.horizontal(right: Radius.circular(28)),
      ),
      onTap: onTap,
    );
  }
}
