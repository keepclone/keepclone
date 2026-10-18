import 'package:flutter/material.dart';

import 'checklist_row.dart';

/// What the checked section's header says. Singular for one, as Keep.
String checkedItemsLabel(int count) =>
    count == 1 ? '1 checked item' : '$count checked items';

/// The checked section's header: a rule, a chevron and the count (V5).
///
/// **The fold is the screen's and never the note's.** It is not
/// written, does not sync and is not undoable, and the section is open
/// every time the note opens — Keep's is the same: a fold in front of
/// the reader, not a property of what they wrote.
class CheckedSectionHeader extends StatelessWidget {
  const CheckedSectionHeader({
    required this.count,
    required this.folded,
    required this.onToggle,
    this.surface,
    super.key,
  });

  /// How many rows are ticked. A greyed parent is not one of them.
  final int count;
  final bool folded;
  final VoidCallback onToggle;

  /// The note's colour as the screen paints it, or null on Default. On
  /// a colour the arrow and the count draw `onSurface`, the ink the fill
  /// is sized for; `onSurfaceVariant` falls below 4.5:1 on some.
  final Color? surface;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colours = theme.colorScheme;
    final quiet = surface == null
        ? colours.onSurfaceVariant
        : colours.onSurface;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        const Divider(height: 17),
        InkWell(
          onTap: onToggle,
          child: Semantics(
            container: true,
            button: true,
            expanded: !folded,
            label: checkedItemsLabel(count),
            excludeSemantics: true,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 40),
              child: Row(
                children: [
                  SizedBox(
                    width: ChecklistColumns.handle,
                    child: Icon(
                      folded ? Icons.chevron_right : Icons.expand_more,
                      size: 20,
                      color: quiet,
                    ),
                  ),
                  const SizedBox(width: ChecklistColumns.handleGap),
                  Expanded(
                    child: Text(
                      checkedItemsLabel(count),
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelLarge?.copyWith(color: quiet),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
