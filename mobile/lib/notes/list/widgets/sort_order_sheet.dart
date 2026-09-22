import 'package:flutter/material.dart';

import '../../../core/core_bindings.dart';

/// Opens the sort sheet over [inForce] and answers the sort chosen, or
/// null when it was dismissed.
///
/// **It holds no order of its own.** It answers a [ViewSort]; the order
/// that sort puts notes in is the core's, applied when a view is opened
/// under it.
///
/// It stays a radio list and stays one tap. A row not in force is taken
/// at its natural direction, so a reversal never carries across and
/// `Date created` cannot quietly mean oldest first. The row in force —
/// or the arrow it carries — turns it around. Only that row has an
/// arrow: one on any other would state a direction the list is not
/// running in.
///
/// **`Manual` carries no arrow at all**: the order is what the notes
/// were dragged into, so there is nothing for a reversal to mean, and
/// tapping it while it is in force answers the sort already in force.
Future<ViewSort?> showSortOrderSheet(
  BuildContext context, {
  required ViewSort inForce,
}) {
  return showModalBottomSheet<ViewSort>(
    context: context,
    builder: (context) => _SortOrderSheet(inForce: inForce),
  );
}

/// The four orders the core sorts by, as the sheet lists them.
enum _Order {
  manual('Manual'),
  lastEdited('Last edited'),
  dateCreated('Date created'),
  title('Title');

  const _Order(this.label);

  final String label;

  bool get reversible => this != _Order.manual;

  static _Order of(ViewSort sort) => switch (sort) {
    ViewSort_Manual() => _Order.manual,
    ViewSort_LastEdited() => _Order.lastEdited,
    ViewSort_DateCreated() => _Order.dateCreated,
    ViewSort_Title() => _Order.title,
  };

  /// This order at its natural direction: newest first for the two
  /// dates, A to Z for the title.
  ViewSort get natural => switch (this) {
    _Order.manual => const ViewSort.manual(),
    _Order.lastEdited => const ViewSort.lastEdited(oldestFirst: false),
    _Order.dateCreated => const ViewSort.dateCreated(oldestFirst: false),
    _Order.title => const ViewSort.title(zToA: false),
  };
}

/// [sort] running the other way. `Manual` has no other way.
ViewSort _flipped(ViewSort sort) => switch (sort) {
  ViewSort_Manual() => sort,
  ViewSort_LastEdited(:final oldestFirst) => ViewSort.lastEdited(
    oldestFirst: !oldestFirst,
  ),
  ViewSort_DateCreated(:final oldestFirst) => ViewSort.dateCreated(
    oldestFirst: !oldestFirst,
  ),
  ViewSort_Title(:final zToA) => ViewSort.title(zToA: !zToA),
};

/// What [sort] reads as, in the order's own words — "Z to A", not
/// "descending", which says nothing to somebody reading a sort sheet.
String? _directionOf(ViewSort sort) => switch (sort) {
  ViewSort_Manual() => null,
  ViewSort_LastEdited(:final oldestFirst) ||
  ViewSort_DateCreated(
    :final oldestFirst,
  ) => oldestFirst ? 'oldest first' : 'newest first',
  ViewSort_Title(:final zToA) => zToA ? 'Z to A' : 'A to Z',
};

/// Whether [sort] runs from the smallest value up: oldest first, or A
/// to Z. What the arrow points by.
bool _ascending(ViewSort sort) => switch (sort) {
  ViewSort_Manual() => true,
  ViewSort_LastEdited(:final oldestFirst) ||
  ViewSort_DateCreated(:final oldestFirst) => oldestFirst,
  ViewSort_Title(:final zToA) => !zToA,
};

class _SortOrderSheet extends StatelessWidget {
  const _SortOrderSheet({required this.inForce});

  final ViewSort inForce;

  @override
  Widget build(BuildContext context) {
    final selected = _Order.of(inForce);
    return SafeArea(
      child: SingleChildScrollView(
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
            RadioGroup<_Order>(
              groupValue: selected,
              // Null is the row in force reporting its second tap, which is
              // the only tap a toggleable radio that is on can report; it
              // means a flip and never a deselection.
              onChanged: (order) => Navigator.of(
                context,
              ).pop(order == null ? _flipped(inForce) : _chosen(order)),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final order in _Order.values)
                    RadioListTile<_Order>(
                      value: order,
                      // What lets the row in force report a tap at all: a
                      // radio that is on is otherwise inert. Off on Manual,
                      // which has nothing to flip.
                      toggleable: order == selected && order.reversible,
                      title: Text(order.label),
                      secondary: order == selected && order.reversible
                          ? _DirectionButton(inForce: inForce)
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

  /// The row tapped: the sort in force if it is that row, otherwise the
  /// row's own order at its natural direction.
  ViewSort _chosen(_Order order) =>
      order == _Order.of(inForce) ? inForce : order.natural;
}

/// The arrow on the row in force: which way it runs now, and a tap that
/// turns it around. The icon states the direction in force; the tooltip
/// states what a press would do.
class _DirectionButton extends StatelessWidget {
  const _DirectionButton({required this.inForce});

  final ViewSort inForce;

  @override
  Widget build(BuildContext context) {
    final other = _flipped(inForce);
    final press = 'Sort ${_directionOf(other)}';
    return IconButton(
      tooltip: press,
      icon: Icon(
        _ascending(inForce) ? Icons.arrow_upward : Icons.arrow_downward,
        semanticLabel: press,
      ),
      onPressed: () => Navigator.of(context).pop(other),
    );
  }
}
