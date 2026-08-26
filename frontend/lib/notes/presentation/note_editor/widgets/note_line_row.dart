import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/widgets.dart';

/// The row one line of a note stands in: the block itself, and everything
/// the note draws around it.
///
/// A marker and not a layout — it renders its child and nothing else. What
/// it exists for is [around]: a drag has to measure the space a line
/// occupies in the note, and a line's own block is not it
/// (`../note_editor_style.dart`, `noteLineWrapper`).
class NoteLineRow extends StatelessWidget {
  const NoteLineRow({super.key, required this.child});

  /// The line, and the rows the note draws above it.
  final Widget child;

  @override
  Widget build(BuildContext context) => child;

  /// The row [line] stands in, or null while the note has not built it.
  ///
  /// **A line's block is not the row it stands in.** A checklist line is
  /// centred in a row of at least `noteBoxedLineMinHeight`, which is applied
  /// *around* the block rather than inside it — so a 24px line occupies a
  /// 48px slot. Stacking blocks puts every unit half its true pitch from the
  /// next, and a drag aimed with those runs away from the finger holding it,
  /// twice as fast as it moves
  /// (`frontend/doc/architecture/editor-screen.md`).
  ///
  /// The block is the answer for a line the wrapper never reached: with
  /// nothing drawn around it, the block is the whole of its row.
  static RenderBox? around(Node line) {
    final context = line.key.currentContext;
    if (context == null) return null;
    RenderBox? row;
    context.visitAncestorElements((ancestor) {
      if (ancestor.widget is! NoteLineRow) return true;
      row = measurable(ancestor.findRenderObject());
      return false;
    });
    return row ?? measurable(context.findRenderObject());
  }

  /// [render] when it is a box that has been laid out, and null while it is
  /// anything else — a render object without a size answers nothing a
  /// measurement can use.
  static RenderBox? measurable(RenderObject? render) {
    if (render is! RenderBox || !render.hasSize || !render.attached) {
      return null;
    }
    return render;
  }
}
