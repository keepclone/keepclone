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
/// **Down moves the line and sideways nests it**, and which of the two a
/// gesture is is decided by its first movement and held for the rest of it
/// (`../line_reorder_drag.dart`). Both are the same grip, because both are
/// the same question about where a line belongs.
///
/// **An immediate multi-drag recognizer, through a [RawGestureDetector]**,
/// which is what Flutter's own `ReorderableDragStartListener` uses. Nothing
/// claims a pointer on the way down: the handle is in the same gesture arena
/// as the note's scroll view and the editor's own selection, and it wins by
/// asking for less movement than any of them — no distance at all, against
/// the device's slop. A pan detector would enter that arena for taps and
/// long presses too.
///
/// **Claiming is not lifting.** The row is taken on the first movement of
/// any size and the drag still has no axis until the finger has gone
/// `kTouchSlop` from where it took hold (`../line_reorder_drag.dart`), so a
/// tap that drifts a pixel shows the row's own shadow where it already sits
/// and writes nothing.
///
/// **It is sized to its own glyph, and the row is what gives it air.** A
/// boxed line stands in a row of at least `noteBoxedLineMinHeight`
/// (`../note_editor_style.dart`), which is what makes a 24dp grip legal
/// beside a 20dp line of text — the figure that used to be implied by
/// sizing the control to the line, and is now stated.
class NoteDragHandle extends StatelessWidget {
  const NoteDragHandle({
    super.key,
    required this.node,
    required this.controller,
  });

  /// The line this handle moves.
  final Node node;

  /// The drag this handle starts, and which every other line of the note is
  /// listening to.
  final LineReorderController controller;

  /// The column the handle stands in.
  ///
  /// Google Keep's own, read off a Galaxy S23 frame where 3px is exactly
  /// 1dp: a 24dp icon box occupying 18 to 42 out from the screen edge, with
  /// a 10 x 15.7 grip drawn inside it.
  ///
  /// A line that may not be moved reserves this and [gap] and draws nothing
  /// in either, so its box sits in the column a movable line's does
  /// (`widgets/note_line_gutter.dart`).
  static const width = 24.0;

  /// What separates the grip from the box beside it.
  ///
  /// Keep's handle ends at 42 and its box begins at 58.
  static const gap = 16.0;

  /// The glyph fills the column, the way Keep's does.
  static const _glyph = width;

  /// How far the finger has to travel before the recognizer takes the
  /// pointer: no distance at all, which is how a grip that exists for one
  /// gesture beats a scroll view asking for the device's own slop.
  ///
  /// A [RawGestureDetector] hands its recognizers no gesture settings, so
  /// without this the handle asks for `kTouchSlop` — 18 pixels, against the
  /// 8 Android hands `Scrollable` — and the scroll view claims the pointer
  /// ten pixels first, every time
  /// (`frontend/doc/architecture/editor-screen.md`).
  static const _claimsAtOnce = DeviceGestureSettings(touchSlop: 0);

  @override
  Widget build(BuildContext context) {
    final editorState = context.read<EditorState>();
    final view = ChecklistView(editorState);
    final units = view.dragUnitsFor(node);
    final at = units.indexWhere((unit) => identical(unit.first, node));
    return Semantics(
      container: true,
      label: 'Reorder line',
      customSemanticsActions: {
        // Each one absent where it cannot be taken, rather than offered and
        // silent: a screen reader reads out what it is given. A move is by a
        // whole family, which is what a drag of the same handle does.
        if (at > 0)
          const CustomSemanticsAction(label: 'Move up'): () =>
              _moveTo(editorState, at - 1),
        if (at >= 0 && at < units.length - 1)
          const CustomSemanticsAction(label: 'Move down'): () =>
              _moveTo(editorState, at + 1),
        if (view.canIndent(node))
          const CustomSemanticsAction(label: 'Indent'): () =>
              _indent(editorState, 1),
        if (view.canOutdent(node))
          const CustomSemanticsAction(label: 'Outdent'): () =>
              _indent(editorState, 0),
      },
      child: Padding(
        // Outside the recognizer on purpose: pressing the gap is a press
        // towards the box, and a drag started there would move a line the
        // user meant to tick.
        padding: const EdgeInsets.only(right: gap),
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
                    (recognizer) => recognizer
                      ..gestureSettings = _claimsAtOnce
                      ..onStart = (globalPosition) =>
                          _take(context, editorState, globalPosition),
                  ),
            },
            child: SizedBox(
              width: width,
              height: _glyph,
              child: Icon(
                Icons.drag_indicator,
                size: _glyph,
                color: AppTheme.noteDragHandle(Theme.of(context).colorScheme),
              ),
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

  /// One slot, in the space the unit has already left — which for a move of
  /// one is the neighbour's own index, in either direction
  /// (`notes/domain/checklist_view.dart`).
  void _moveTo(EditorState editorState, int index) =>
      unawaited(ChecklistView(editorState).moveLine(node, index));

  void _indent(EditorState editorState, int indent) =>
      unawaited(ChecklistView(editorState).setIndent(node, indent: indent));
}
