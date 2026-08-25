import 'package:flutter/material.dart';

/// The pill in the app bar: a tap target that opens search, plus the two
/// controls Keep puts inside the same pill -- column count and sort order.
///
/// It is not a live [TextField]. Tapping it opens the search page, which is
/// where typing happens; a field here would compete with that page for
/// focus and leave two places to type the same query.
class NotesSearchBar extends StatelessWidget {
  const NotesSearchBar({
    super.key,
    required this.columnCount,
    required this.onTap,
    required this.onToggleColumns,
    required this.onSelectOrder,
  });

  final int columnCount;
  final VoidCallback onTap;
  final VoidCallback onToggleColumns;
  final VoidCallback onSelectOrder;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final singleColumn = columnCount == 1;

    return Material(
      color: theme.colorScheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(28),
      clipBehavior: Clip.antiAlias,
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                child: Text(
                  'search',
                  style: theme.textTheme.bodyLarge?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: singleColumn ? 'Two columns' : 'Single column',
            icon: Icon(
              singleColumn ? Icons.grid_view : Icons.view_agenda,
              semanticLabel: singleColumn ? 'Two columns' : 'Single column',
            ),
            onPressed: onToggleColumns,
          ),
          IconButton(
            tooltip: 'Sort order',
            icon: const Icon(Icons.sort, semanticLabel: 'Sort order'),
            onPressed: onSelectOrder,
          ),
        ],
      ),
    );
  }
}
