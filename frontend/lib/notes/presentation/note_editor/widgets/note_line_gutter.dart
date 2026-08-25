import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../domain/checklist_view.dart';
import '../line_reorder_controller.dart';
import 'note_checkbox.dart';
import 'note_drag_handle.dart';

/// What stands in front of one line while the note shows its checkboxes: the
/// handle it is dragged by, then the box it is ticked with.
///
/// **One gutter, not two slots.** Only one of the two slots the packaged
/// block wrapper offers is drawn unconditionally, and the other is behind a
/// `MouseRegion` — so the handle joins the box in the slot that is always
/// there rather than taking the empty one beside it
/// (`frontend/doc/architecture/editor-screen.md`). Keeping them together is
/// also what makes them one thing to indent sideways: a level of nesting
/// moves the whole gutter and the words after it, as one row.
///
/// **A line that cannot be moved shows no handle and keeps its width.** A
/// trashed note and one frozen by sync are read, and a ticked line's place
/// is the note's own order to decide — a grip on either is a control that
/// lies. But the boxes still have to sit in the column a movable line's do,
/// or ticking a line, or opening a note in the trash, would shift its whole
/// text sideways.
class NoteLineGutter extends StatelessWidget {
  const NoteLineGutter({
    super.key,
    required this.node,
    required this.lineHeight,
    required this.controller,
  });

  /// The line this gutter belongs to.
  final Node node;

  /// How tall a body line is, which is what both controls are sized to.
  final double lineHeight;

  /// The drag a handle starts.
  final LineReorderController controller;

  /// How far one level of nesting insets a row.
  ///
  /// Exactly the column the box stands in, so a nested line's box sits where
  /// its parent's words begin — the step a bulleted line already indents its
  /// text by, and the same one Google Keep nests a checklist item with.
  static const indentStep = NoteCheckbox.width + NoteCheckbox.gap;

  @override
  Widget build(BuildContext context) {
    final editorState = context.read<EditorState>();
    final movable = editorState.editable && !ChecklistView.isChecked(node);
    return Row(
      mainAxisSize: MainAxisSize.min,
      // The line's own row starts its children at the top, and a wrapped line
      // keeps one gutter beside its first visual line rather than a centred
      // one beside its middle.
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (movable)
          NoteDragHandle(
            node: node,
            lineHeight: lineHeight,
            controller: controller,
          )
        else
          const SizedBox(width: NoteDragHandle.width),
        NoteCheckbox(node: node, lineHeight: lineHeight),
      ],
    );
  }
}
