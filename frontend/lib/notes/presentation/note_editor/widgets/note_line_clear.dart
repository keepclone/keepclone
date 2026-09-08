import 'dart:async';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../domain/checklist_view.dart';

/// The control at the end of one checklist line that takes the item away,
/// and the column every boxed line reserves for it.
///
/// **It stands in the line's own row, not in the gutter.** The gutter rides
/// in the block's `actionTrailingBuilder`, which is a slot *in front of* the
/// block, and nothing put there can reach the other end of the line — so
/// this joins the row `noteLineWrapper` already draws around the block
/// (`../note_editor_style.dart`), against the note's own 16dp inset.
///
/// **The column is reserved whether or not the glyph is drawn**, which is
/// the stance `NoteLineGutter` takes for the handle at the other end: a
/// control that appeared and disappeared with the caret would re-wrap the
/// line it appeared on, on every tap.
///
/// **One line shows it: the one the selection is confined to.** Google
/// Keep's items are separate text fields and a selection cannot leave one,
/// and this is the nearest rule over a single document — a caret and a word
/// selected inside one line both show it, and a selection dragged across
/// two shows it nowhere.
///
/// **The selection is listened to here and nowhere else in the note's
/// chrome.** `_NoteLine` already rebuilds on the node and on the checked
/// section; putting the caret in there as well would repaint every header,
/// every copy of a parent and every inset on the note each time the caret
/// moved a character.
class NoteLineClear extends StatelessWidget {
  const NoteLineClear({super.key, required this.node});

  /// The line this control clears.
  final Node node;

  /// The column the glyph stands in.
  ///
  /// The same 24dp box the handle and the checkbox stand in, so the three
  /// controls on a line read as one family.
  static const width = 24.0;

  /// What separates it from the words beside it.
  static const gap = 12.0;

  /// The glyph inside the column.
  ///
  /// Smaller than the column, unlike the box and the grip, which fill
  /// theirs: Google Keep draws the cross lighter than the checkbox it sits
  /// across the line from, and a full-column cross reads as a second
  /// control competing with it.
  static const glyph = 20.0;

  @override
  Widget build(BuildContext context) {
    final editorState = context.read<EditorState>();
    // A note this device may not write, and a note in the trash, keep the
    // column and offer nothing in it: a control whose only purpose is to
    // write is a control that lies when it cannot.
    if (!editorState.editable) return const SizedBox(width: width + gap);
    return ListenableBuilder(
      listenable: editorState.selectionNotifier,
      builder: (context, _) => _isFocused(editorState)
          ? _ClearControl(
              onTap: () => unawaited(ChecklistView(editorState).clear(node)),
            )
          : const SizedBox(width: width + gap),
    );
  }

  /// Whether the note's selection is confined to this line.
  bool _isFocused(EditorState editorState) {
    final selection = editorState.selection;
    return selection != null &&
        selection.isSingle &&
        selection.start.path.equals(node.path);
  }
}

/// The cross itself, on the one line that shows it.
class _ClearControl extends StatelessWidget {
  const _ClearControl({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      button: true,
      label: 'Clear item',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          // Opaque, and the tap goes no further: a cross pressed on a line
          // is not a tap into its text, so the caret never lands in the line
          // that is about to be taken away -- the same stance `NoteCheckbox`
          // takes one column in from the other end.
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Padding(
            // Inside the detector, so what separates the cross from the
            // words is part of what can be pressed.
            padding: const EdgeInsets.only(left: NoteLineClear.gap),
            child: SizedBox(
              width: NoteLineClear.width,
              height: NoteLineClear.width,
              child: Icon(
                Icons.close,
                size: NoteLineClear.glyph,
                color: AppTheme.noteLineClear(Theme.of(context).colorScheme),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
