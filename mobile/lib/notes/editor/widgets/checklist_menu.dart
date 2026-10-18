import 'package:flutter/material.dart';

/// What the checklist menu offers, in the order it lists them —
/// `frontend/`'s wording, which was Keep's (V3).
enum ChecklistCommand {
  hide('Hide checkboxes'),
  uncheckAll('Uncheck all items', needsATick: true),
  deleteChecked('Delete checked items', needsATick: true);

  const ChecklistCommand(this.label, {this.needsATick = false});

  final String label;

  /// Whether the entry has anything to act on only once a row is
  /// ticked. The entry's own property, so a fourth entry has to say
  /// which side of it it falls on.
  final bool needsATick;
}

/// The menu beside the title while — and only while — the boxes show.
///
/// The two entries that need a tick are **absent, not greyed**, while
/// nothing is ticked: they read as what can be done to the ticked
/// items, and on a list with none there is nothing for them to say.
class ChecklistMenu extends StatelessWidget {
  const ChecklistMenu({
    required this.anythingTicked,
    required this.readOnly,
    required this.onSelected,
    this.surface,
    super.key,
  });

  final bool anythingTicked;

  /// Everything here writes, so a note that refuses edits greys the
  /// whole control; the screen's own answer says why.
  final bool readOnly;
  final ValueChanged<ChecklistCommand> onSelected;

  /// The note's colour as the screen paints it, or null on Default,
  /// where the icon keeps the theme's. On a colour it draws
  /// `onSurface`, the editor's one ink there. Only while enabled: the
  /// button takes it as an enabled-only foreground, so a greyed menu
  /// keeps the SDK's faded ink.
  final Color? surface;

  static const name = 'Checkbox options';

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<ChecklistCommand>(
      enabled: !readOnly,
      iconColor: surface == null
          ? null
          : Theme.of(context).colorScheme.onSurface,
      tooltip: name,
      icon: const Icon(Icons.more_vert, semanticLabel: name),
      onSelected: onSelected,
      itemBuilder: (context) => [
        for (final command in ChecklistCommand.values)
          if (anythingTicked || !command.needsATick)
            PopupMenuItem(value: command, child: Text(command.label)),
      ],
    );
  }
}
