import 'package:flutter/material.dart';

import '../../../domain/note_sort_direction.dart';
import '../../../domain/note_sort_order.dart';

/// Bottom sheet for picking the list order, and the direction it runs in.
///
/// Returns both, or null when dismissed without choosing. A record rather
/// than a class: two enums travelling one hop, and the call site names them
/// both anyway.
///
/// It stays a radio list and stays one tap. Tapping a row that is not in
/// force picks that order at its natural direction, so a reversal never
/// carries across and "Date created" cannot quietly mean oldest first.
/// Tapping the row that is in force -- or the arrow it carries -- turns it
/// around. Only that row has an arrow: one on any other would state a
/// direction the list is not running in.
///
/// **Manual is the exception, and carries no arrow at all**: the order is
/// what the user dragged the notes into, so there is nothing for a reversal
/// to mean, and tapping the row while it is in force closes the sheet having
/// changed nothing (`notes/domain/note_sort_order.dart`).
Future<({NoteSortOrder order, NoteSortDirection direction})?>
showSortOrderSheet(
  BuildContext context, {
  required NoteSortOrder selected,
  required NoteSortDirection direction,
}) {
  return showModalBottomSheet<
    ({NoteSortOrder order, NoteSortDirection direction})
  >(
    context: context,
    builder: (context) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'Sort by',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
          ),
          RadioGroup<NoteSortOrder>(
            groupValue: selected,
            // Null is the row in force reporting its second tap, which is
            // the only tap a toggleable radio that is on can report; it
            // means a flip and never a deselection.
            onChanged: (value) => Navigator.of(context).pop(
              value == null
                  ? (order: selected, direction: direction.flipped)
                  : (order: value, direction: value.naturalDirection),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final order in NoteSortOrder.values)
                  RadioListTile<NoteSortOrder>(
                    value: order,
                    // What lets the row already in force report a tap at
                    // all: a radio that is on is otherwise inert, and its
                    // second job is to flip. Off on an order that does not
                    // reverse, so the row is inert again and a tap on it
                    // dismisses the sheet unchanged.
                    toggleable: order == selected && order.reversible,
                    title: Text(order.label),
                    secondary: order == selected && order.reversible
                        ? _DirectionButton(order: order, direction: direction)
                        : null,
                  ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

/// The arrow on the row the list is running in: which way it goes now, and
/// a tap that turns it around.
///
/// The icon states the direction in force and the tooltip states what a
/// press would do, in the order's own words -- "Sort Z to A", not "Sort
/// descending", which says nothing to somebody reading a sort sheet.
class _DirectionButton extends StatelessWidget {
  const _DirectionButton({required this.order, required this.direction});

  final NoteSortOrder order;
  final NoteSortDirection direction;

  @override
  Widget build(BuildContext context) {
    final other = direction.flipped;
    return IconButton(
      // Never null here: this button is built only for a reversible order,
      // which is the same condition that gives one a label.
      tooltip: 'Sort ${order.directionLabel(other)}',
      icon: Icon(switch (direction) {
        NoteSortDirection.ascending => Icons.arrow_upward,
        NoteSortDirection.descending => Icons.arrow_downward,
      }, semanticLabel: 'Sort ${order.directionLabel(other)}'),
      onPressed: () =>
          Navigator.of(context).pop((order: order, direction: other)),
    );
  }
}
