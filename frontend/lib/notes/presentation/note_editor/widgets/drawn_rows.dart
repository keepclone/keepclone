/// The rows a checklist draws that its document does not hold: the header
/// above the ticked lines, and the copy of a parent whose child has sunk
/// away from it.
///
/// Both ride inside the wrapper of the line they head
/// (`../note_editor_style.dart`) rather than being inserted as rows of the
/// page. The page's items are mapped onto the document root's children one
/// for one when the editor works out which lines are on screen, so a row
/// inserted among them shifts that window and degrades the caret.
///
/// **Neither answers the editor's own gestures.** A tap inside a row the
/// document does not hold would otherwise fall through to the selection
/// service, which resolves it against the nearest line's rectangle and puts
/// the caret in whichever line is underneath. Refused, it drops the caret
/// instead — which is what a tap on the note's own header already does.
library;

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../../core/theme/app_theme.dart';
import 'note_checkbox.dart';
import 'note_drag_handle.dart';

/// The `N checked items` header, and the control that collapses them.
///
/// Google Keep's own row: a rule across the note, a count, and a chevron
/// that folds the ticked lines away. Collapsing is the screen's business and
/// is never written to the note — it does not sync, it is not undoable, and
/// reopening the note shows the section expanded.
class CheckedSectionHeader extends StatelessWidget {
  const CheckedSectionHeader({
    super.key,
    required this.count,
    required this.collapsed,
    required this.onToggle,
  });

  /// How many lines of the note are ticked.
  final int count;

  /// Whether the ticked lines are folded away.
  final bool collapsed;

  /// Folds them away, or brings them back.
  final VoidCallback onToggle;

  /// What the row reads. Singular for one, which is what Keep says too.
  static String labelFor(int count) =>
      count == 1 ? '1 checked item' : '$count checked items';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InertToTheEditor(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          const Divider(height: 17),
          InkWell(
            onTap: onToggle,
            child: Semantics(
              container: true,
              button: true,
              expanded: !collapsed,
              label: labelFor(count),
              child: Row(
                children: [
                  SizedBox(
                    width: NoteDragHandle.width,
                    child: Icon(
                      collapsed ? Icons.chevron_right : Icons.expand_more,
                      size: 20,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  Expanded(
                    child: Text(
                      labelFor(count),
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
        ],
      ),
    );
  }
}

/// The copy of a parent drawn above a ticked line nested under it.
///
/// A ticked child sinks into the checked section and its parent stays in the
/// unticked list, so without this the section would show a line nested under
/// nothing. **It is one line shown in two places, never two lines**: the copy
/// carries no handle, answers no tap, and is not part of the document. The
/// line it copies is up in the list where it can be ticked, and one screen
/// offering two controls for one action is worse than either.
///
/// It shows the parent's words and not the parent's widget: `Node.key` is a
/// `GlobalKey`, so a block cannot be built a second time
/// (`frontend/doc/architecture/editor-screen.md`).
class DuplicatedParentLine extends StatelessWidget {
  const DuplicatedParentLine({
    super.key,
    required this.parent,
    required this.lineHeight,
  });

  /// The line this is a copy of.
  final Node parent;

  /// How tall a body line is, so the drawn box matches the real ones.
  final double lineHeight;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InertToTheEditor(
      child: IgnorePointer(
        child: Semantics(
          container: true,
          label: 'Parent of the item below',
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(width: NoteDragHandle.width),
              Padding(
                padding: const EdgeInsets.only(right: NoteCheckbox.gap),
                child: SizedBox(
                  width: NoteCheckbox.width,
                  height: lineHeight,
                  child: Icon(
                    Icons.check_box_outline_blank,
                    size: 20,
                    color: AppTheme.noteCheckbox(theme.colorScheme),
                  ),
                ),
              ),
              Expanded(
                child: Text(
                  parent.delta?.toPlainText() ?? '',
                  style: theme.textTheme.bodyLarge,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Keeps the editor's selection service off whatever is drawn inside it.
///
/// The editor resolves a tap by finding the line whose rectangle is nearest
/// to it, so a tap on a row the document does not hold lands in the line
/// below. A [SelectionGestureInterceptor] is the packaged way to say no; the
/// widget that uses it inside `appflowy_editor` is not exported, and it is
/// forty lines to restate.
///
/// A refused tap **clears** the selection rather than leaving it: that is
/// what the service does with one, and it is what the note's own header and
/// footer already answer with.
///
/// **Each one registers under its own key**, because the service holds the
/// interceptors in a map: two rows sharing a key would leave one of them
/// registered after the other was gone.
class InertToTheEditor extends StatefulWidget {
  const InertToTheEditor({super.key, required this.child});

  final Widget child;

  @override
  State<InertToTheEditor> createState() => _InertToTheEditorState();
}

class _InertToTheEditorState extends State<InertToTheEditor> {
  static var _drawn = 0;

  late final String _key = 'note-drawn-row-${_drawn++}';
  late final EditorState _editorState = context.read<EditorState>();

  @override
  void initState() {
    super.initState();
    _editorState.selectionService.registerGestureInterceptor(
      SelectionGestureInterceptor(key: _key, canTap: _isOutside),
    );
  }

  @override
  void dispose() {
    _editorState.selectionService.unregisterGestureInterceptor(_key);
    super.dispose();
  }

  /// Whether [details] landed anywhere but on this row.
  ///
  /// A row the note has not laid out yet covers nothing, so it refuses
  /// nothing.
  bool _isOutside(TapDownDetails details) {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return true;
    return !box.paintBounds.contains(box.globalToLocal(details.globalPosition));
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
