import 'package:flutter/material.dart';

import '../../../../core/theme/app_theme.dart';
import '../../labels/labels_screen.dart';
import 'add_to_note_sheet.dart';
import 'not_yet_implemented_dialog.dart';
import 'note_actions_sheet.dart';
import 'note_colour_sheet.dart';
import 'say_why_disabled.dart';

/// A note's place in the trash, and the only two things left to do with it.
///
/// One object rather than three parameters on the bar, so that "trashed" and
/// "here is what restoring does" cannot be passed separately and disagree: a
/// bar with a trash has both actions, and one without has neither.
class TrashActions {
  const TrashActions({
    required this.trashedAt,
    required this.onRestore,
    required this.onDeleteForever,
    required this.onDisabledTap,
  });

  /// When the note went to the trash, which titles the more sheet.
  final DateTime trashedAt;

  final VoidCallback onRestore;
  final VoidCallback onDeleteForever;

  /// Says why a tap on one of the controls the trash disables did nothing.
  ///
  /// It travels with the trash for the same reason the two actions do: what
  /// the bar has to say is a consequence of where the note is, and a bar that
  /// could be told one without the other could say the wrong thing.
  final VoidCallback onDisabledTap;
}

/// The editor's bottom action bar: add, colour, markup, undo, redo and more.
///
/// Much of what it offers is a placeholder, and that is the point — the bar
/// is the frame the rest of the editor work hangs on, so its shape is built
/// once and each entry is wired as its own feature lands. An entry whose
/// feature does not exist opens [showNotYetImplementedDialog] rather than
/// being absent, which is what makes the shape visible.
///
/// It takes facts rather than the `EditorSession` that has them, so that it
/// can be driven from a test without a session, a database and a sync
/// module behind it.
class EditorBottomBar extends StatelessWidget {
  const EditorBottomBar({
    super.key,
    required this.noteId,
    required this.lastEditedAt,
    required this.canUndo,
    required this.canRedo,
    required this.canFormat,
    required this.onUndo,
    required this.onRedo,
    required this.onMarkup,
    required this.onDelete,
    required this.onColourChosen,
    required this.onAddition,
    this.omittedAdditions = const {},
    this.colour,
    this.noteColour,
    this.readOnly = false,
    this.trash,
  });

  final String noteId;

  /// What the note is painting, or null when it has no colour.
  ///
  /// A second thing from [colour] and not a replacement for it: that one is
  /// the hex the palette opens on, this one is what the row's chrome is a
  /// step off. The bar takes the rendered colour rather than rendering the
  /// hex itself, because the screen already resolved it once for the body
  /// and the two must not disagree.
  final Color? noteColour;

  /// When the note was last edited, which titles the more sheet.
  final DateTime lastEditedAt;

  final bool canUndo;
  final bool canRedo;

  /// Whether the note's caret is in its body, which is the only place
  /// formatting has anything to act on.
  ///
  /// A third reason beside [readOnly] and the trash, not a rewrite of
  /// either: those are about the note refusing writes, this is about where
  /// the user is in it. False on a note just opened to be read, where there
  /// is no caret anywhere, and while the caret is in the title — the note's
  /// title is one plain string on the record and carries no markup at all.
  final bool canFormat;

  final VoidCallback onUndo;
  final VoidCallback onRedo;

  /// Asks for the markup strip. What replaces this bar with it is the
  /// screen's business, not the bar's: the two rows share the strip and
  /// nothing else.
  final VoidCallback onMarkup;

  /// Moves the note to the trash and leaves it.
  ///
  /// The bar reports the choice and does none of it: trashing needs the
  /// note service, the route to pop and a messenger to offer the undo on,
  /// and this bar is built from facts so a test can drive it without any of
  /// them.
  final VoidCallback onDelete;

  /// The note's colour as `#RRGGBB`, or null for Default.
  ///
  /// The bar carries it only so the palette opens with the right tile
  /// ticked; what it paints is the strip's business, not a control's.
  final String? colour;

  /// Reports the colour the user picked, null being Default.
  ///
  /// The bar reports and does not write, the same way [onDelete] does: the
  /// sheet is meant to serve `F023`'s selection over several notes too, and a
  /// control that reached for a note service could not.
  final ValueChanged<String?> onColourChosen;

  /// Reports what the add sheet was asked for.
  ///
  /// Four of the five are still placeholders and the fifth turns the note's
  /// checkbox mode on; which is which is the screen's to know, because it is
  /// the only one holding the document.
  final ValueChanged<NoteAddition> onAddition;

  /// Entries to leave out of the add sheet altogether.
  ///
  /// Left out rather than greyed, which is a different statement: a note
  /// already showing its checkboxes has nothing left for that entry to do,
  /// while [readOnly] is about the note refusing writes at all.
  final Set<NoteAddition> omittedAdditions;

  /// Whether this note is one this device may not write.
  ///
  /// It hides undo and redo, because undoing writes the document back,
  /// disables markup, and disables the entries behind the more button that
  /// would write. The placeholders stay: they write nothing on any note.
  final bool readOnly;

  /// The note's place in the trash, or null while it is live.
  ///
  /// **Everything here writes, so in the trash everything is disabled -- bar
  /// the more button.** Even the placeholders go grey, unlike on a read-only
  /// note: there they stay offered because the feature behind them will
  /// eventually work on that note, while a note in the trash is not one
  /// anybody is about to colour or attach a photo to. What is left is the one
  /// control that can take the note out of this state.
  ///
  /// The greyed controls still answer a tap, through [SayWhyDisabled], with
  /// the same notice the note's body gives. The more button is left out of
  /// that: it is the way out of the trash, and it works.
  final TrashActions? trash;

  @override
  Widget build(BuildContext context) {
    final trashed = trash != null;
    final sayWhy = trash?.onDisabledTap;
    // Shown as a pair once there is any history, rather than each appearing
    // with its own stack: `canRedo` is only ever true directly after an
    // undo, so per-control visibility would move the rest of the bar
    // sideways on every undo and redo.
    final showHistory = !readOnly && !trashed && (canUndo || canRedo);
    // No `BottomAppBar`: the chrome is on the controls, so a filled surface
    // across the screen would be a band of colour between the note and the
    // keyboard and the circles would read as part of it. What that widget
    // also supplied has to be put back by hand, and only some of it: the
    // `SafeArea` keeps the row clear of the gesture inset, which is `B014`'s
    // and not decoration, while its 80dp height is dropped — the strip is as
    // tall as its buttons, and every dp it gives up is a line of note.
    // `F053` will give this wrapper a surface that appears while the note
    // scrolls under it; until then it paints nothing, which is the right
    // resting state for a note too short to scroll.
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: IconButtonTheme(
          data: AppTheme.circularActions(
            Theme.of(context).colorScheme,
            noteColour: noteColour,
          ),
          child: Row(
            children: [
              SayWhyDisabled(
                onTap: sayWhy,
                child: _AddToNoteButton(
                  enabled: !trashed,
                  readOnly: readOnly,
                  omit: omittedAdditions,
                  onChosen: onAddition,
                ),
              ),
              SayWhyDisabled(
                onTap: sayWhy,
                child: _ColourButton(
                  enabled: !trashed,
                  colour: colour,
                  onChosen: onColourChosen,
                ),
              ),
              SayWhyDisabled(
                onTap: sayWhy,
                child: _MarkupButton(
                  onMarkup: readOnly || trashed || !canFormat ? null : onMarkup,
                ),
              ),
              if (showHistory) ...[
                _UndoButton(enabled: canUndo, onUndo: onUndo),
                _RedoButton(enabled: canRedo, onRedo: onRedo),
              ],
              const Spacer(),
              _MoreButton(
                noteId: noteId,
                lastEditedAt: lastEditedAt,
                onDelete: onDelete,
                readOnly: readOnly,
                trash: trash,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Opens the sheet of things that can be added to a note, and reports what
/// was chosen.
///
/// It carries out none of them, the way [_MoreButton] carries out only what
/// needs nothing but a route: one of these entries turns the note's checkbox
/// mode on, which is the document's business and the screen's to reach.
class _AddToNoteButton extends StatelessWidget {
  const _AddToNoteButton({
    required this.enabled,
    required this.readOnly,
    required this.omit,
    required this.onChosen,
  });

  final bool enabled;
  final bool readOnly;
  final Set<NoteAddition> omit;
  final ValueChanged<NoteAddition> onChosen;

  Future<void> _open(BuildContext context) async {
    final chosen = await showAddToNoteSheet(
      context,
      readOnly: readOnly,
      omit: omit,
    );
    if (chosen == null || !context.mounted) return;
    onChosen(chosen);
  }

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: 'Add',
      icon: const Icon(Icons.add_box_outlined, semanticLabel: 'Add'),
      onPressed: enabled ? () => _open(context) : null,
    );
  }
}

/// Opens the palette on the note's current colour, and passes on every
/// choice made in it.
///
/// The sheet stays open and applies as it goes, so this reports each tap
/// rather than one outcome at the end.
class _ColourButton extends StatelessWidget {
  const _ColourButton({
    required this.enabled,
    required this.colour,
    required this.onChosen,
  });

  final bool enabled;
  final String? colour;
  final ValueChanged<String?> onChosen;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: 'Colour',
      icon: const Icon(Icons.palette_outlined, semanticLabel: 'Colour'),
      onPressed: enabled
          ? () => showNoteColourSheet(
              context,
              selected: colour,
              onChosen: onChosen,
            )
          : null,
    );
  }
}

/// Asks for the markup strip in place of this bar.
///
/// Disabled rather than hidden on a note this device may not write, unlike
/// undo and redo: those come and go with the history, while formatting is
/// offered on every note, and a greyed control is how the bar says "here,
/// but not on this one" — the same answer the labels entry gives.
///
/// **It now has a second reason to be greyed, and the argument carries over
/// unchanged.** Formatting acts on the body, so the button goes grey while
/// the note's caret is anywhere else — in the title, or nowhere at all. It
/// keeps its place in the row rather than leaving it: the row would jump
/// sideways every time the title was tapped, and Keep greys its own
/// underlined **A** in place for exactly this case.
class _MarkupButton extends StatelessWidget {
  const _MarkupButton({required this.onMarkup});

  final VoidCallback? onMarkup;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: 'Formatting',
      icon: const Icon(Icons.text_format, semanticLabel: 'Formatting'),
      onPressed: onMarkup,
    );
  }
}

class _UndoButton extends StatelessWidget {
  const _UndoButton({required this.enabled, required this.onUndo});

  final bool enabled;
  final VoidCallback onUndo;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: 'Undo',
      icon: const Icon(Icons.undo, semanticLabel: 'Undo'),
      onPressed: enabled ? onUndo : null,
    );
  }
}

class _RedoButton extends StatelessWidget {
  const _RedoButton({required this.enabled, required this.onRedo});

  final bool enabled;
  final VoidCallback onRedo;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: 'Redo',
      icon: const Icon(Icons.redo, semanticLabel: 'Redo'),
      onPressed: enabled ? onRedo : null,
    );
  }
}

/// Opens the sheet of actions on the note as a whole, and carries out the
/// two of them that exist.
///
/// Two sheets, chosen by where the note is: a note in the trash is offered
/// restore and delete-forever, and nothing else
/// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`).
class _MoreButton extends StatelessWidget {
  const _MoreButton({
    required this.noteId,
    required this.lastEditedAt,
    required this.onDelete,
    required this.readOnly,
    required this.trash,
  });

  final String noteId;
  final DateTime lastEditedAt;
  final VoidCallback onDelete;
  final bool readOnly;
  final TrashActions? trash;

  Future<void> _open(BuildContext context) async {
    final trashed = trash;
    if (trashed != null) {
      await _openInTrash(context, trashed);
      return;
    }
    final chosen = await showNoteActionsSheet(
      context,
      lastEditedAt: lastEditedAt,
      readOnly: readOnly,
    );
    if (chosen == null || !context.mounted) return;
    // Exhaustive on purpose: the task that builds one of these is told by
    // the compiler where its entry is wired.
    switch (chosen) {
      case NoteAction.labels:
        await openLabelSelection(context, noteIds: [noteId]);
      case NoteAction.delete:
        onDelete();
      case NoteAction.searchInNote:
      case NoteAction.copy:
      case NoteAction.send:
        await showNotYetImplementedDialog(context, feature: chosen.label);
    }
  }

  Future<void> _openInTrash(BuildContext context, TrashActions trash) async {
    final chosen = await showTrashedNoteActionsSheet(
      context,
      trashedAt: trash.trashedAt,
    );
    if (chosen == null) return;
    // Exhaustive for the reason the sheet above is: both of these end the
    // screen, so a third entry added here has to say what it does about that.
    switch (chosen) {
      case TrashedNoteAction.restore:
        trash.onRestore();
      case TrashedNoteAction.deleteForever:
        trash.onDeleteForever();
    }
  }

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: 'More',
      icon: const Icon(Icons.more_vert, semanticLabel: 'More'),
      onPressed: () => _open(context),
    );
  }
}
