import 'dart:async';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../domain/checklist_view.dart';
import '../../note_text_styles.dart';

/// The box in front of one line while the note shows its checkboxes.
///
/// It rides in the gutter, behind the handle the line is dragged by
/// (`widgets/note_line_gutter.dart`) — and that gutter rides in the block's
/// `actionTrailingBuilder` slot, which is the only always-visible one: the
/// slot beside it is gated behind a `MouseRegion` and would leave every box
/// invisible on a phone (`frontend/doc/architecture/editor-screen.md`).
///
/// **One box per line, however many visual lines that line wraps to**, and
/// aligned to the first of them: the wrapper's row already starts its
/// children at the top, so nothing here centres the box over the block.
///
/// **It never changes the line's height.** The tap target is widened
/// sideways only, and the box is exactly as tall as a body line — which is
/// the shortest line a note has, so no line grows around it and the pitch
/// `B015` fixed survives the mode being switched on.
class NoteCheckbox extends StatelessWidget {
  const NoteCheckbox({super.key, required this.node, required this.lineHeight});

  /// The line this box belongs to. Its `checked` attribute is what the box
  /// shows and what a tap changes.
  final Node node;

  /// How tall a body line is, so the box can fill one without making a line
  /// taller than the text on it.
  final double lineHeight;

  /// As wide as the column a bulleted line gives its bullet, so a boxed line
  /// and a boxed bulleted line indent their text by the same step.
  ///
  /// It is also one level of nesting: a line nested under another is inset
  /// by exactly this column plus [gap] (`widgets/note_line_gutter.dart`).
  ///
  /// The three numbers here come from `../../note_text_styles.dart`, which a
  /// card scales to its own body size so a checklist reads the same on both
  /// screens. They stay `static const`, because [NoteLineGutter.indentStep]
  /// is built from two of them.
  static const width = noteCheckboxColumn;

  /// What separates the box from the words beside it.
  static const gap = noteCheckboxGap;

  /// Sized to the body text it stands beside rather than to [lineHeight],
  /// which is the line *box* and carries the leading above and below it.
  static const _glyph = noteCheckboxGlyph;

  @override
  Widget build(BuildContext context) {
    final editorState = context.read<EditorState>();
    final checked = ChecklistView.isChecked(node);
    return Semantics(
      container: true,
      checked: checked,
      label: 'Checkbox',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          // Opaque, and the tap goes no further: a box tapped on a note being
          // read is not a tap into the text, so the caret stays where it was
          // and the keyboard stays down -- the same stance AppFlowy's own
          // checkbox takes.
          behavior: HitTestBehavior.opaque,
          // A note this device may not write, and a note in the trash, show
          // their boxes and refuse to tick them.
          onTap: editorState.editable
              ? () => unawaited(
                  ChecklistView(
                    editorState,
                  ).setChecked(node, checked: !checked),
                )
              : null,
          child: Padding(
            padding: const EdgeInsets.only(right: gap),
            child: SizedBox(
              width: width,
              height: lineHeight,
              child: Icon(
                checked ? Icons.check_box : Icons.check_box_outline_blank,
                size: _glyph,
                color: AppTheme.noteCheckbox(Theme.of(context).colorScheme),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
