import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/core_bindings.dart';
import '../../editor/widgets/say_why_disabled.dart';
import '../notes_destination.dart';

/// The left navigation pane, laid out the way Keep's is: destinations,
/// then the account's labels, then the things you rarely touch.
///
/// **Drawn whole, with the entries that are not built yet saying so.**
/// The shape of the app is legible on a handset before every part of it
/// exists, and the sibling units that fill these in change one tile
/// each rather than re-laying the drawer out.
///
/// Notes, each label, Archive and Trash are destinations: the list shows
/// them in place and the drawer marks the one showing. The label rows
/// sit under a "Labels" heading whose Edit button, like Create new
/// label, pushes the labels screen over the list: neither is a view of
/// notes. The heading is drawn with no labels too, as the old client
/// drew it.
///
/// **The labels are drawn in the order `Labels` answered them**, which
/// is the core's own fold with merged and purged ids already out. The
/// only one dropped is a label carrying `trashed`. Nothing here orders
/// or compares a name.
class NotesDrawer extends StatelessWidget {
  const NotesDrawer({
    super.key,
    required this.showing,
    required this.labels,
    required this.labelsUnread,
    required this.onDestination,
    required this.onLabels,
    required this.onCreateLabel,
    required this.onSettings,
    required this.onAccount,
  });

  /// The destination the list is showing, which its tile marks.
  final NotesDestination showing;

  /// The account's labels as `Labels` last answered them.
  final List<Label> labels;

  /// The last `Labels` read was refused or not answered, which the
  /// drawer says rather than drawing an account with no labels.
  final bool labelsUnread;

  /// Shows another destination. The drawer has closed by then.
  final ValueChanged<NotesDestination> onDestination;

  /// Each of these pushes a screen. The drawer has closed by then.
  final VoidCallback onLabels;
  final VoidCallback onCreateLabel;
  final VoidCallback onSettings;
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
            _DestinationTile(
              showing: showing,
              onDestination: onDestination,
              icon: Icons.lightbulb_outline,
              destination: NotesDestination.notes,
            ),
            const Divider(),
            _LabelsHeading(onEdit: onLabels),
            for (final label in labels)
              if (!label.trashed)
                _DestinationTile(
                  showing: showing,
                  onDestination: onDestination,
                  icon: Icons.label_outline,
                  destination: NotesDestination.label(label),
                ),
            if (labelsUnread)
              const ListTile(
                enabled: false,
                leading: Icon(Icons.label_off_outlined),
                title: Text('Your labels could not be read'),
              ),
            _ScreenTile(
              icon: Icons.add,
              label: 'Create new label',
              onTap: onCreateLabel,
            ),
            const Divider(),
            _DestinationTile(
              showing: showing,
              onDestination: onDestination,
              icon: Icons.archive_outlined,
              destination: NotesDestination.archive,
            ),
            _DestinationTile(
              showing: showing,
              onDestination: onDestination,
              icon: Icons.delete_outline,
              destination: NotesDestination.trash,
            ),
            _ScreenTile(
              icon: Icons.settings_outlined,
              label: 'Settings',
              onTap: onSettings,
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

/// A view the list can show: its tile marked while it is showing, and a
/// tap that closes the drawer and shows it.
class _DestinationTile extends StatelessWidget {
  const _DestinationTile({
    required this.showing,
    required this.onDestination,
    required this.icon,
    required this.destination,
  });

  final NotesDestination showing;
  final ValueChanged<NotesDestination> onDestination;
  final IconData icon;
  final NotesDestination destination;

  @override
  Widget build(BuildContext context) {
    return _DrawerTile(
      icon: icon,
      label: destination.title,
      selected: destination == showing,
      onTap: () {
        Navigator.of(context).pop();
        onDestination(destination);
      },
    );
  }
}

/// "Labels" over the label rows, with the Edit button on its line that
/// closes the drawer, then asks for the labels screen.
class _LabelsHeading extends StatelessWidget {
  const _LabelsHeading({required this.onEdit});

  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 8, 8, 0),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                'Labels',
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
          ),
          TextButton(
            onPressed: () {
              Navigator.of(context).pop();
              onEdit();
            },
            child: const Text('Edit', semanticsLabel: 'Edit labels'),
          ),
        ],
      ),
    );
  }
}

/// A screen of its own: a tap closes the drawer, then asks for it.
class _ScreenTile extends StatelessWidget {
  const _ScreenTile({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return _DrawerTile(
      icon: icon,
      label: label,
      selected: false,
      onTap: () {
        Navigator.of(context).pop();
        onTap();
      },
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
