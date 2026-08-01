import 'package:flutter/material.dart';

import '../../../domain/note_sort_order.dart';

/// Bottom sheet for picking the list order.
///
/// Returns the chosen order, or null when dismissed without choosing.
Future<NoteSortOrder?> showSortOrderSheet(
  BuildContext context, {
  required NoteSortOrder selected,
}) {
  return showModalBottomSheet<NoteSortOrder>(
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
          for (final order in NoteSortOrder.values)
            RadioListTile<NoteSortOrder>(
              value: order,
              groupValue: selected,
              title: Text(order.label),
              onChanged: (value) => Navigator.of(context).pop(value),
            ),
        ],
      ),
    ),
  );
}
