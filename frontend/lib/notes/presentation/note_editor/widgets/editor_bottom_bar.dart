import 'package:flutter/material.dart';

import '../../labels/labels_screen.dart';
import 'add_to_note_sheet.dart';
import 'not_yet_implemented_dialog.dart';
import 'note_actions_sheet.dart';
import 'note_colour_sheet.dart';

/// The editor's bottom action bar: add, colour, markup, undo, redo and more.
///
/// Most of what it offers is a placeholder, and that is the point — the bar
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
    required this.onUndo,
    required this.onRedo,
    required this.onMarkup,
    required this.onDelete,
    this.readOnly = false,
  });

  final String noteId;

  /// When the note was last edited, which titles the more sheet.
  final DateTime lastEditedAt;

  final bool canUndo;
  final bool canRedo;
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

  /// Whether this note is one this device may not write.
  ///
  /// It hides undo and redo, because undoing writes the document back,
  /// disables markup, and disables the entries behind the more button that
  /// would write. The placeholders stay: they write nothing on any note.
  final bool readOnly;

  @override
  Widget build(BuildContext context) {
    // Shown as a pair once there is any history, rather than each appearing
    // with its own stack: `canRedo` is only ever true directly after an
    // undo, so per-control visibility would move the rest of the bar
    // sideways on every undo and redo.
    final showHistory = !readOnly && (canUndo || canRedo);
    return BottomAppBar(
      child: Row(
        children: [
          const _AddToNoteButton(),
          const _ColourButton(),
          _MarkupButton(onMarkup: readOnly ? null : onMarkup),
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
          ),
        ],
      ),
    );
  }
}

/// Opens the sheet of things that can be added to a note, none of which can
/// be added yet.
class _AddToNoteButton extends StatelessWidget {
  const _AddToNoteButton();

  Future<void> _open(BuildContext context) async {
    final chosen = await showAddToNoteSheet(context);
    if (chosen == null || !context.mounted) return;
    await showNotYetImplementedDialog(context, feature: chosen.label);
  }

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: 'Add',
      icon: const Icon(Icons.add_box_outlined),
      onPressed: () => _open(context),
    );
  }
}

class _ColourButton extends StatelessWidget {
  const _ColourButton();

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: 'Colour',
      icon: const Icon(Icons.palette_outlined),
      onPressed: () => showNoteColourSheet(context),
    );
  }
}

/// Asks for the markup strip in place of this bar.
///
/// Disabled rather than hidden on a note this device may not write, unlike
/// undo and redo: those come and go with the history, while formatting is
/// offered on every note, and a greyed control is how the bar says "here,
/// but not on this one" — the same answer the labels entry gives.
class _MarkupButton extends StatelessWidget {
  const _MarkupButton({required this.onMarkup});

  final VoidCallback? onMarkup;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: 'Formatting',
      icon: const Icon(Icons.text_format),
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
      icon: const Icon(Icons.undo),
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
      icon: const Icon(Icons.redo),
      onPressed: enabled ? onRedo : null,
    );
  }
}

/// Opens the sheet of actions on the note as a whole, and carries out the
/// two of them that exist.
class _MoreButton extends StatelessWidget {
  const _MoreButton({
    required this.noteId,
    required this.lastEditedAt,
    required this.onDelete,
    required this.readOnly,
  });

  final String noteId;
  final DateTime lastEditedAt;
  final VoidCallback onDelete;
  final bool readOnly;

  Future<void> _open(BuildContext context) async {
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
        await openLabelSelection(context, noteId: noteId);
      case NoteAction.delete:
        onDelete();
      case NoteAction.searchInNote:
      case NoteAction.copy:
      case NoteAction.send:
        await showNotYetImplementedDialog(context, feature: chosen.label);
    }
  }

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: 'More',
      icon: const Icon(Icons.more_vert),
      onPressed: () => _open(context),
    );
  }
}
