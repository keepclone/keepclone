import 'package:flutter/material.dart';

import '../checklist_fields.dart';
import 'caret_anchor.dart';

/// The columns every checklist row stands in, drawn rows included, so
/// the words of an item, a greyed parent and `List item` all begin in
/// one place.
abstract final class ChecklistColumns {
  static const handle = 24.0;

  /// Keep's handle ends at 42dp and its box begins at 58.
  static const handleGap = 16.0;
  static const box = 24.0;
  static const boxGap = 12.0;
  static const clear = 24.0;
  static const clearGap = 12.0;

  /// One level of nesting: a nested row's box stands where its parent's
  /// words begin.
  static const indent = box + boxGap;

  /// The row a line stands in, whatever the line's own height. It is
  /// what keeps a run of boxes from reading as touching — and it is
  /// the row, not the field, that a drag measures.
  static const minHeight = 48.0;

  /// What centres one line of text in [minHeight].
  static const pad = 12.0;

  /// How much of a ticked row is left standing, box and words alike.
  /// Not Material's half for the disabled: a ticked item is still
  /// content, read back and brought back by `Uncheck all`, so it stays
  /// readable in both brightnesses. It is Keep's grey on every note, so
  /// on some colours the words fall below the 4.5:1 text rule, down to
  /// 3.16:1 on Fog in dark: a chosen exception (RFC027, ADR-0033 r10).
  static const tickedOpacity = 0.65;
}

/// One item: its handle, its box, its field, and the `X` while the caret
/// is in it.
///
/// It draws a row the answer named and decides nothing about it — not
/// whether it is ticked, not whether it is nested, not what a tap on
/// its box does to the rows around it.
class ChecklistRowView extends StatelessWidget {
  const ChecklistRowView({
    required this.field,
    required this.checked,
    required this.nested,
    required this.readOnly,
    required this.onTick,
    required this.onClear,
    this.handle,
    this.sideways = 0,
    this.showsClear,
    this.surface,
    super.key,
  });

  final RowField field;
  final bool checked;
  final bool nested;
  final bool readOnly;

  /// The note's colour as the screen paints it, or null on Default. On
  /// a colour the box and the `X` draw `onSurface`, the ink the fill is
  /// sized for; `onSurfaceVariant` falls below 3:1 on some of them.
  final Color? surface;

  /// The handle, or null for a row that offers none: a ticked row is
  /// not dragged, and a note that refuses edits moves nothing.
  final Widget? handle;
  final VoidCallback onTick;
  final VoidCallback onClear;

  /// How far sideways a drag draws the handle, the box and the words.
  /// The `X` is not moved: it stands in its own column.
  final double sideways;

  /// Whether the `X` is drawn, as a drag decides it; null leaves it to
  /// the caret.
  final bool? showsClear;

  @override
  Widget build(BuildContext context) {
    final colours = Theme.of(context).colorScheme;
    final ink = surface == null ? colours.onSurfaceVariant : colours.onSurface;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: ChecklistColumns.minHeight),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: ChecklistColumns.pad),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Transform.translate(
                offset: Offset(sideways, 0),
                child: _Item(
                  field: field,
                  checked: checked,
                  nested: nested,
                  readOnly: readOnly,
                  handle: handle,
                  onTick: onTick,
                  ink: ink,
                ),
              ),
            ),
            _Clear(
              field: field,
              readOnly: readOnly,
              shown: showsClear,
              onTap: onClear,
              ink: ink,
            ),
          ],
        ),
      ),
    );
  }
}

/// Everything on a row but its `X`: the indent, the handle, the box and
/// the words — what a sideways drag moves.
class _Item extends StatelessWidget {
  const _Item({
    required this.field,
    required this.checked,
    required this.nested,
    required this.readOnly,
    required this.handle,
    required this.onTick,
    required this.ink,
  });

  final RowField field;
  final bool checked;
  final bool nested;
  final bool readOnly;
  final Widget? handle;
  final VoidCallback onTick;

  /// What the box is drawn in, before a tick dims it.
  final Color ink;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (nested) const SizedBox(width: ChecklistColumns.indent),
        SizedBox(width: ChecklistColumns.handle, child: handle),
        const SizedBox(width: ChecklistColumns.handleGap),
        Expanded(
          child: Opacity(
            opacity: checked ? ChecklistColumns.tickedOpacity : 1,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _Box(
                  checked: checked,
                  ink: ink,
                  onTap: readOnly ? null : onTick,
                ),
                Expanded(
                  child: _RowText(
                    field: field,
                    checked: checked,
                    readOnly: readOnly,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// The box. A tap on it goes no further: a box is not a tap into the
/// text, so the caret stays where it was and the keyboard stays put.
class _Box extends StatelessWidget {
  const _Box({required this.checked, required this.ink, required this.onTap});

  final bool checked;
  final Color ink;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      checked: checked,
      label: 'Checkbox',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.only(right: ChecklistColumns.boxGap),
          child: Icon(
            checked ? Icons.check_box : Icons.check_box_outline_blank,
            size: ChecklistColumns.box,
            color: ink,
          ),
        ),
      ),
    );
  }
}

/// The row's own field: one line, wrapping, the core's marks painted by
/// its controller as the body's are.
class _RowText extends StatelessWidget {
  const _RowText({
    required this.field,
    required this.checked,
    required this.readOnly,
  });

  final RowField field;
  final bool checked;
  final bool readOnly;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.bodyLarge?.copyWith(
      height: 1.25,
      decoration: checked ? TextDecoration.lineThrough : null,
    );
    return CaretAnchorTarget(
      anchor: field.anchor,
      child: TextField(
        controller: field.controller,
        focusNode: field.focusNode,
        readOnly: readOnly,
        maxLines: null,
        keyboardType: TextInputType.multiline,
        textInputAction: TextInputAction.newline,
        textCapitalization: TextCapitalization.sentences,
        style: style,
        cursorWidth: 1,
        cursorColor: theme.colorScheme.onSurface,
        decoration: const InputDecoration(
          border: InputBorder.none,
          isCollapsed: true,
        ),
      ),
    );
  }
}

/// The `X` that takes the item away (V7), on the row the caret is in and
/// no other. The column is kept either way: a control appearing with
/// the caret would re-wrap the line it appeared on, on every tap.
///
/// [shown] overrides the caret while a drag runs: the drag never draws
/// an `X`, and the row in the hand keeps the one it had when lifted.
class _Clear extends StatelessWidget {
  const _Clear({
    required this.field,
    required this.readOnly,
    required this.shown,
    required this.onTap,
    required this.ink,
  });

  final RowField field;
  final bool readOnly;
  final bool? shown;
  final VoidCallback onTap;
  final Color ink;

  static const _width = ChecklistColumns.clear + ChecklistColumns.clearGap;

  @override
  Widget build(BuildContext context) {
    if (readOnly || shown == false) {
      return const SizedBox(width: _width);
    }
    return ListenableBuilder(
      listenable: field.focusNode,
      builder: (context, _) {
        if (shown != true && !field.focusNode.hasFocus) {
          return const SizedBox(width: _width);
        }
        return Semantics(
          container: true,
          button: true,
          label: 'Clear item',
          child: GestureDetector(
            // Opaque, so the tap never lands in the line about to go.
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.only(left: ChecklistColumns.clearGap),
              child: Icon(Icons.close, size: 20, color: ink),
            ),
          ),
        );
      },
    );
  }
}

/// The unticked parent drawn above its ticked children in the checked
/// section. One line shown in two places, never two lines: no handle,
/// no box to tick, no field, and a tap on it moves no caret. The line
/// itself is up in the unchecked rows, where it can be acted on.
class ContextRowView extends StatelessWidget {
  const ContextRowView({required this.text, super.key});

  final String text;

  /// Material's strength for what is on screen and cannot be acted on,
  /// below a ticked row's so the copy never heads its section as the
  /// row that looks most like a control.
  static const opacity = 0.38;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return IgnorePointer(
      child: Semantics(
        container: true,
        label: 'Parent of the item below',
        child: Opacity(
          opacity: opacity,
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: ChecklistColumns.minHeight,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                vertical: ChecklistColumns.pad,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(
                    width: ChecklistColumns.handle + ChecklistColumns.handleGap,
                  ),
                  Padding(
                    padding: const EdgeInsets.only(
                      right: ChecklistColumns.boxGap,
                    ),
                    child: Icon(
                      Icons.check_box_outline_blank,
                      size: ChecklistColumns.box,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  Expanded(
                    child: Text(
                      text,
                      style: theme.textTheme.bodyLarge?.copyWith(height: 1.25),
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

/// `+ List item` (V6): drawn after the last unticked row, and the only
/// row a checklist with no items has. It is never a line — it carries no
/// box, no handle and no `X`, because there is no item there yet.
class AddListItemRow extends StatelessWidget {
  const AddListItemRow({required this.onTap, this.surface, super.key});

  final VoidCallback onTap;

  /// The note's colour as the screen paints it, or null on Default. On
  /// a colour the `+` and its words draw `onSurface`, the ink the fill
  /// is sized for; `onSurfaceVariant` falls below 4.5:1 on some.
  final Color? surface;

  /// Keep's wording, and what the row shows.
  static const label = 'List item';

  /// What a screen reader is told: the action, not a plus sign.
  static const name = 'Add list item';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colours = theme.colorScheme;
    final quiet = surface == null
        ? colours.onSurfaceVariant
        : colours.onSurface;
    return InkWell(
      onTap: onTap,
      child: Semantics(
        container: true,
        button: true,
        label: name,
        excludeSemantics: true,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: ChecklistColumns.minHeight,
          ),
          child: Row(
            children: [
              const SizedBox(
                width: ChecklistColumns.handle + ChecklistColumns.handleGap,
              ),
              Padding(
                padding: const EdgeInsets.only(right: ChecklistColumns.boxGap),
                child: Icon(
                  Icons.add,
                  size: ChecklistColumns.box,
                  color: quiet,
                ),
              ),
              Expanded(
                child: Text(
                  label,
                  style: theme.textTheme.bodyLarge?.copyWith(color: quiet),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
