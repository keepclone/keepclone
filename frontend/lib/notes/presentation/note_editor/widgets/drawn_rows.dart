/// The rows a checklist draws that its document does not hold: the header
/// above the ticked lines, the copy of a parent whose child has sunk away
/// from it, and the row that adds a line.
///
/// All three ride inside the wrapper of the line they head
/// (`../note_editor_style.dart`) rather than being inserted as rows of the
/// page. The page's items are mapped onto the document root's children one
/// for one when the editor works out which lines are on screen, so a row
/// inserted among them shifts that window and degrades the caret. The one
/// exception is a note cleared to nothing: there is no line and so no
/// wrapper, and the screen draws the row in the editor's footer
/// (`../note_editor_screen.dart`).
///
/// **Inside the wrapper is not inside the line's own row.** [AddListItemRow]
/// follows an unticked line, and the row a line stands in is the slot a drag
/// measures — so it stands beside that row rather than in it. The other two
/// head a *ticked* line, which no drag ever measures, and are inside it.
///
/// **None of them answers the editor's own gestures.** A tap inside a row
/// the document does not hold would otherwise fall through to the selection
/// service, which resolves it against the nearest line's rectangle and puts
/// the caret in whichever line is underneath. Refused, it drops the caret
/// instead — which is what a tap on the note's own header already does. A
/// row that is itself a control takes the tap before the editor sees it,
/// and the caret goes where that control puts it.
library;

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../../core/theme/app_theme.dart';
import '../../checked_items_label.dart';
import '../../note_text_styles.dart';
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
              label: checkedItemsLabel(count),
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
                      checkedItemsLabel(count),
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
///
/// **Every figure in it is a real line's.** The columns come from the two
/// controls a real gutter is built from, and the words are drawn with the
/// style the editor itself lays every line out in — read off the
/// `EditorState` rather than taken from the theme, which carries Material's
/// document pitch and not the note's (`../note_editor_style.dart`). The row
/// it stands in is the wrapper's, the same one the line below it stands in.
class DuplicatedParentLine extends StatelessWidget {
  const DuplicatedParentLine({super.key, required this.parent});

  /// How much of the copy is left standing.
  ///
  /// A figure of its own rather than [AppTheme.checkedLineOpacity], because
  /// the copy is not a ticked line: everything else in the checked section
  /// is dimmed, and a copy drawn level with them would head that section as
  /// its brightest, most actionable-looking row while being the one row that
  /// answers nothing at all.
  ///
  /// 0.38 is Material's strength for something that is on screen and cannot
  /// be acted on, which is exactly what this is. It is also low enough to
  /// put the copy visibly below a ticked line rather than a shade below it.
  ///
  /// **It is exempt from the 4.5:1 the rest of this app's text holds**, and
  /// no opacity that clears that bar can be dimmer than a ticked line — the
  /// two rules do not both fit. The exemption is deliberate: the copy is a
  /// second rendering of words that stand at full strength one section up on
  /// the same screen, and it says only "the item below belongs to that one".
  /// What has to be read is up there. On a dark coloured note this takes the
  /// words near 2:1, which is accepted rather than overlooked.
  ///
  /// It lives here and not in `AppTheme` because the note editor is the only
  /// thing that draws a copy of a parent, and a figure one widget uses is
  /// that widget's.
  static const opacity = 0.38;

  /// The line this is a copy of.
  final Node parent;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final asALineIsDrawn = context
        .read<EditorState>()
        .editorStyle
        .textStyleConfiguration
        .text;
    return InertToTheEditor(
      child: IgnorePointer(
        child: Semantics(
          container: true,
          label: 'Parent of the item below',
          child: Opacity(
            opacity: opacity,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(
                  width: NoteDragHandle.width + NoteDragHandle.gap,
                ),
                Padding(
                  padding: const EdgeInsets.only(right: NoteCheckbox.gap),
                  child: SizedBox(
                    width: NoteCheckbox.width,
                    height: noteCheckboxGlyph,
                    child: Icon(
                      Icons.check_box_outline_blank,
                      size: noteCheckboxGlyph,
                      color: AppTheme.noteCheckbox(theme.colorScheme),
                    ),
                  ),
                ),
                Expanded(
                  child: Text(
                    parent.delta?.toPlainText() ?? '',
                    style: asALineIsDrawn,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The `+ List item` row a checklist always offers, and the only way back
/// into a note that has been cleared to nothing.
///
/// Google Keep's own row: it stands after the last unticked item and above
/// the checked section, it is there whether the note holds ten lines or
/// none, and tapping it appends an empty item and puts the caret in it
/// ([ChecklistView.addItem]).
///
/// **It is drawn and never a node of the document.** Nothing about it
/// reaches `content_json`, sync or undo, and it carries no box, no handle
/// and no cross of its own — there is no item there yet to tick, move or
/// take away.
///
/// **Its columns are a real line's**, so the words begin where the words of
/// the items above them do and the `+` stands in the box's column. The row
/// states its own height rather than taking the wrapper's, because the
/// whole of it is one control: a line's row centres a short block inside
/// 48dp and leaves the rest of the slot to the editor, and a row where 12dp
/// at each end drops the caret instead of adding an item is a control the
/// finger can miss.
class AddListItemRow extends StatelessWidget {
  const AddListItemRow({super.key, required this.onTap});

  /// Appends an empty unticked line and puts the caret in it.
  final VoidCallback onTap;

  /// What the row says. Keep's own wording, and an English literal like
  /// every other label on this screen.
  static const label = 'List item';

  /// What a screen reader is told, which has to be the action and not the
  /// row's words: `+ List item` read aloud is a plus sign.
  static const name = 'Add list item';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InertToTheEditor(
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: noteBoxedLineMinHeight),
          // A `heightFactor`, for the reason a line's own row has one: the
          // note renders in a list that hands its items an unbounded height,
          // and an alignment with nothing to shrink-wrap resolves to
          // infinity there (`../note_editor_style.dart`).
          child: Align(
            heightFactor: 1,
            child: Semantics(
              container: true,
              button: true,
              label: name,
              child: Row(
                children: [
                  const SizedBox(
                    width: NoteDragHandle.width + NoteDragHandle.gap,
                  ),
                  Padding(
                    padding: const EdgeInsets.only(right: NoteCheckbox.gap),
                    child: SizedBox(
                      width: NoteCheckbox.width,
                      height: noteCheckboxGlyph,
                      child: Icon(
                        Icons.add,
                        size: noteCheckboxGlyph,
                        // The scheme's own quiet role, the way the section
                        // header takes it: a drawn row is chrome, and the
                        // box's colour names the box.
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      label,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyLarge?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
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
