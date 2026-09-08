import 'dart:async';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../domain/checklist_view.dart';
import 'delete_checked_items_dialog.dart';
import 'say_why_disabled.dart';

/// What the note's title offers at its top-right corner while — and only
/// while — the note is showing its checkboxes.
///
/// It is the counterpart of the add sheet's `Checkboxes` entry: that entry
/// turns the mode on and disappears, and this menu appears over the title and
/// is where the mode is managed from and switched off again. Google Keep puts
/// the same three entries in the same corner.
///
/// **It stands on the note rather than on the chrome above it**, which is
/// what puts the one control that is about the note's *content* beside the
/// content it acts on, and leaves the row it came from carrying one kind of
/// thing: what acts on the note as a record.
///
/// **It is a menu rather than three actions**, because none of the three is
/// something to reach for often and three glyphs over a title would bury the
/// title.
///
/// The two entries that need something ticked are absent rather than greyed
/// while nothing is: they are read as a list of what can be done to the
/// ticked lines, and on a list with none there is nothing for them to say.
class ChecklistMenu extends StatelessWidget {
  const ChecklistMenu({
    super.key,
    required this.editorState,
    required this.readOnly,
    required this.onDisabledTap,
  });

  final EditorState editorState;

  /// Whether this note is one this device may not write. Everything in this
  /// menu writes, so the whole control goes with it — the same answer pin and
  /// archive give beside it.
  final bool readOnly;

  /// Says why a tap on the disabled control did nothing, or null when there
  /// is nothing to say. Non-null only in the trash.
  final VoidCallback? onDisabledTap;

  @override
  Widget build(BuildContext context) {
    // The root is what carries the mode, and flipping it is an ordinary
    // transaction on the document -- so this listens to the node rather than
    // waiting for the note's row to come back from the database, which is
    // several awaits away and would leave this control a frame behind the
    // boxes.
    return ListenableBuilder(
      listenable: editorState.document.root,
      builder: (context, _) {
        if (!ChecklistView(editorState).isShowing) {
          return const SizedBox.shrink();
        }
        return SayWhyDisabled(
          onTap: onDisabledTap,
          child: PopupMenuButton<ChecklistCommand>(
            enabled: !readOnly,
            tooltip: 'Checkbox options',
            // The `more_vert` the bottom strip's own overflow wears, and
            // the argument against sharing it went with the move: two
            // identical glyphs read as one control that moved only while
            // both are chrome at opposite ends of one screen. This one is on
            // the note, where `more_vert` is what says "there is a menu
            // here" and a picture of a checklist over a list of checkboxes
            // says nothing the note is not already showing.
            icon: const Icon(
              Icons.more_vert,
              semanticLabel: 'Checkbox options',
            ),
            // No fill, so no `IconButtonTheme`: this stands on the note with
            // nothing under it, and M3 hands an icon button a foreground a
            // step below the note's own text unless it is told otherwise.
            style: AppTheme.bareGlyphs(Theme.of(context).colorScheme).style,
            itemBuilder: _entries,
            onSelected: (command) => unawaited(_run(context, command)),
          ),
        );
      },
    );
  }

  List<PopupMenuEntry<ChecklistCommand>> _entries(BuildContext context) {
    final hasChecked = ChecklistView(editorState).hasCheckedItems;
    return [
      for (final command in ChecklistCommand.values)
        if (hasChecked || !command.needsACheckedItem)
          PopupMenuItem(
            key: ValueKey(command),
            value: command,
            child: Text(command.label),
          ),
    ];
  }

  /// Carries out [command], asking first where hiding would silently take
  /// something away.
  ///
  /// The other two ask nothing: each is one undoable transaction, and the
  /// bar at the other end of the note offers the undo.
  Future<void> _run(BuildContext context, ChecklistCommand command) async {
    final view = ChecklistView(editorState);
    switch (command) {
      case ChecklistCommand.hide:
        if (!view.hasCheckedItems) {
          await view.hide();
          return;
        }
        final deleteThem = await askAboutCheckedItems(context);
        if (deleteThem == null) return;
        await view.hide(deleteCheckedItems: deleteThem);
      case ChecklistCommand.uncheckAll:
        await view.uncheckAll();
      case ChecklistCommand.deleteChecked:
        await view.deleteCheckedItems();
    }
  }
}

/// What the menu offers, in the order it lists them.
enum ChecklistCommand {
  hide('Hide checkboxes'),
  uncheckAll('Uncheck all items', needsACheckedItem: true),
  deleteChecked('Delete checked items', needsACheckedItem: true);

  const ChecklistCommand(this.label, {this.needsACheckedItem = false});

  final String label;

  /// Whether this entry has anything to act on only once a line is ticked.
  ///
  /// The entry's own property rather than a list the menu keeps, for the
  /// reason `NoteAction.writes` is one: the rule is about the entry, and a
  /// fourth entry added here has to say which side of it it falls on.
  final bool needsACheckedItem;
}
