import 'dart:async';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:provider/provider.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../domain/checklist_view.dart';
import '../line_reorder_controller.dart';

/// The grip a boxed line is dragged by, in front of its box.
///
/// **The handle is what drags, not the row.** A press anywhere else in the
/// line is still a press into the text — a caret, a selection, or a scroll of
/// the note — which is the split Google Keep makes and the only one that
/// leaves a checklist readable with a finger.
///
/// **An immediate multi-drag recognizer, through a [RawGestureDetector]**,
/// which is what Flutter's own `ReorderableDragStartListener` uses and for
/// the reason it uses it: it claims the pointer on the way down, ahead of the
/// scroll view's slop and ahead of the editor's own long press, so a drag
/// that starts here can never come out as a scroll or as a text selection. A
/// pan detector would have to win a fight it does not reliably win.
///
/// **It never changes the line's height**, the rule the box beside it already
/// keeps: exactly one body line tall, so a line does not grow around it
/// (`widgets/note_checkbox.dart`).
class NoteDragHandle extends StatelessWidget {
  const NoteDragHandle({
    super.key,
    required this.node,
    required this.lineHeight,
    required this.controller,
  });

  /// The line this handle moves.
  final Node node;

  /// How tall a body line is, so the handle can fill one without making a
  /// line taller than the text on it.
  final double lineHeight;

  /// The drag this handle starts, and which every other line of the note is
  /// listening to.
  final LineReorderController controller;

  /// The column the handle stands in, a little narrower than the box's 26 so
  /// that the pair reads as a grip and a control rather than two controls.
  ///
  /// A note that refuses edits reserves exactly this and draws nothing in it,
  /// so its boxes sit in the column a writable note's do
  /// (`widgets/note_line_gutter.dart`).
  static const width = 24.0;

  /// Sized to the box's glyph rather than to [lineHeight], which is the line
  /// *box* and carries the leading above and below it.
  static const _glyph = 20.0;

  @override
  Widget build(BuildContext context) {
    final editorState = context.read<EditorState>();
    final siblings = node.parent?.children ?? const <Node>[];
    final at = siblings.indexOf(node);
    return Semantics(
      container: true,
      label: 'Reorder line',
      customSemanticsActions: {
        // Absent at the end it cannot move towards, rather than offered and
        // silent: a screen reader reads out what it is given.
        if (at > 0)
          const CustomSemanticsAction(label: 'Move up'): () =>
              _moveTo(editorState, at - 1),
        if (at >= 0 && at < siblings.length - 1)
          const CustomSemanticsAction(label: 'Move down'): () =>
              _moveTo(editorState, at + 1),
      },
      child: MouseRegion(
        cursor: SystemMouseCursors.grab,
        child: RawGestureDetector(
          behavior: HitTestBehavior.opaque,
          gestures: {
            ImmediateMultiDragGestureRecognizer:
                GestureRecognizerFactoryWithHandlers<
                  ImmediateMultiDragGestureRecognizer
                >(
                  ImmediateMultiDragGestureRecognizer.new,
                  (recognizer) =>
                      recognizer.onStart = (globalPosition) =>
                          _take(context, editorState, globalPosition),
                ),
          },
          child: SizedBox(
            width: width,
            height: lineHeight,
            child: Icon(
              Icons.drag_indicator,
              size: _glyph,
              color: AppTheme.noteDragHandle(Theme.of(context).colorScheme),
            ),
          ),
        ),
      ),
    );
  }

  /// Hands the pointer to [controller], or declines it on a note that
  /// refuses edits — where there is no handle to press in the first place,
  /// and where a move would be refused a transaction anyway.
  Drag? _take(
    BuildContext context,
    EditorState editorState,
    Offset globalPosition,
  ) {
    if (!editorState.editable) return null;
    return controller.grab(
      line: node,
      editorState: editorState,
      context: context,
      globalPosition: globalPosition,
    );
  }

  /// One slot, in the space the line has already left — which for a move of
  /// one is the neighbour's own index, in either direction
  /// (`notes/domain/checklist_view.dart`).
  void _moveTo(EditorState editorState, int index) =>
      unawaited(ChecklistView(editorState).moveLine(node, index));
}
