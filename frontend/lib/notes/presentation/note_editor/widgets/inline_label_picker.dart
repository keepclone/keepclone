import 'package:flutter/material.dart';

import '../../../domain/label_entry.dart';

/// The card of labels offered for a `#label` being typed.
///
/// Rows in, callbacks out: it holds no index, no editor and no idea what a
/// choice does. What it is offered and in what order is
/// [LabelIndex.matching]'s and [LabelIndex.nameToCreate]'s to decide, which
/// is what keeps label order one rule and lets this be driven straight from
/// a widget test.
///
/// **The create entry comes first.** It is the one row whose text the user
/// typed themselves, so it is where they look, and it must not move down the
/// list as matches appear and disappear underneath it.
class InlineLabelPicker extends StatelessWidget {
  const InlineLabelPicker({
    super.key,
    required this.matches,
    required this.nameToCreate,
    required this.onSelect,
    required this.onCreate,
    this.maxHeight = 220,
  });

  final List<ActiveLabel> matches;

  /// The name the first row offers to create, or null when there is nothing
  /// to create -- an empty query, or one an existing label answers to.
  final String? nameToCreate;

  final ValueChanged<ActiveLabel> onSelect;
  final ValueChanged<String> onCreate;

  /// How tall the card may grow before its rows scroll. A picker that grew
  /// with the label set would cover the note it is being typed into.
  final double maxHeight;

  @override
  Widget build(BuildContext context) {
    final create = nameToCreate;
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: ListView(
          shrinkWrap: true,
          padding: EdgeInsets.zero,
          children: [
            if (create != null)
              ListTile(
                key: const ValueKey('create-label'),
                dense: true,
                leading: const Icon(Icons.add),
                title: Text('Create "$create"'),
                onTap: () => onCreate(create),
              ),
            for (final label in matches)
              ListTile(
                key: ValueKey('pick-${label.id}'),
                dense: true,
                leading: const Icon(Icons.label_outline),
                title: Text(label.name),
                onTap: () => onSelect(label),
              ),
          ],
        ),
      ),
    );
  }
}
