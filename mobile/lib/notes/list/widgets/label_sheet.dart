import 'package:flutter/material.dart';

import '../../../core/core_bindings.dart';

/// How much of a selection carries one label.
enum LabelCoverage { all, some, none }

/// Opens the label sheet over a selection: every untrashed label, in the
/// order `Labels` answered them, each ticked, dashed or empty by
/// [coverage].
///
/// A press on a ticked row takes the label off every selected note
/// ([onRemove]); a press on a dashed or an empty one puts it on every
/// selected note ([onAdd]) — Keep's tri-state, and the frontend's.
///
/// **It does not create labels.** Creating, renaming and trashing a
/// label are the labels screen's.
///
/// **Nothing here orders, folds or compares a name.** The labels come
/// ordered by the core's own fold, with merged and purged ids already
/// out; the only thing dropped is a label carrying `trashed`, which the
/// core calls hidden from the picker. [coverage] is answered by label
/// id.
///
/// Like the colour sheet it stays open and applies live, holding each
/// row's new state itself so the tick moves without waiting for the
/// notes to come back.
Future<void> showLabelSheet(
  BuildContext context, {
  required List<Label> labels,
  required Map<String, LabelCoverage> coverage,
  required ValueChanged<String> onAdd,
  required ValueChanged<String> onRemove,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (context) => _LabelSheet(
      labels: [
        for (final label in labels)
          if (!label.trashed) label,
      ],
      coverage: coverage,
      onAdd: onAdd,
      onRemove: onRemove,
    ),
  );
}

class _LabelSheet extends StatefulWidget {
  const _LabelSheet({
    required this.labels,
    required this.coverage,
    required this.onAdd,
    required this.onRemove,
  });

  final List<Label> labels;
  final Map<String, LabelCoverage> coverage;
  final ValueChanged<String> onAdd;
  final ValueChanged<String> onRemove;

  @override
  State<_LabelSheet> createState() => _LabelSheetState();
}

class _LabelSheetState extends State<_LabelSheet> {
  late final Map<String, LabelCoverage> _coverage = {...widget.coverage};

  LabelCoverage _of(String labelId) => _coverage[labelId] ?? LabelCoverage.none;

  void _press(String labelId) {
    final removing = _of(labelId) == LabelCoverage.all;
    setState(
      () => _coverage[labelId] = removing
          ? LabelCoverage.none
          : LabelCoverage.all,
    );
    if (removing) {
      widget.onRemove(labelId);
    } else {
      widget.onAdd(labelId);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.7,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Text(
                'Label',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            if (widget.labels.isEmpty)
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 8, 16, 24),
                child: Text('No labels yet'),
              )
            else
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: widget.labels.length,
                  itemBuilder: (context, index) {
                    final label = widget.labels[index];
                    return _LabelRow(
                      name: label.name,
                      coverage: _of(label.id),
                      onPressed: () => _press(label.id),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// One label: ticked when every selected note carries it, dashed when
/// some do, empty when none do.
class _LabelRow extends StatelessWidget {
  const _LabelRow({
    required this.name,
    required this.coverage,
    required this.onPressed,
  });

  final String name;
  final LabelCoverage coverage;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return CheckboxListTile(
      tristate: true,
      value: switch (coverage) {
        LabelCoverage.all => true,
        LabelCoverage.some => null,
        LabelCoverage.none => false,
      },
      secondary: const Icon(Icons.label_outline),
      title: Text(name),
      onChanged: (_) => onPressed(),
    );
  }
}
