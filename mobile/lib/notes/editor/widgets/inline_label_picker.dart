import 'package:flutter/material.dart';
import 'package:keepclone/core/core_bindings.dart' show Label;

/// What a `#` under the caret offers: making the label that was typed,
/// then the labels that answer to it.
///
/// **The create row comes first, always.** With `Workout` on file,
/// typing `#work` offers `Create "work"` above `Workout`: the person
/// typed `work`, and the label they meant is more often the one they
/// are spelling than the one that starts the same way.
///
/// **It is offered for every token, `Work` on file or not.** Whether
/// `work` is the name `Work` already has is the core's to answer — it
/// folds `ß` and case by one rule, and a second fold here would offer
/// or hide the row by another — and a create it refuses as in use ends
/// on the label holding the name.
///
/// **The rows are drawn as given.** Which labels answer to the token —
/// accents and `ß` folded, the label trash left out — is the core's
/// `LabelsMatching`, asked by the screen; the create row waits for none
/// of it.
///
/// It is at most 280 by 220 and takes less where its parent gives less:
/// cut short, its rows scroll inside it. Where it stands is
/// `AtTheCaret`'s; the card has no margin, so the box it is laid out in
/// is the card that is seen.
class InlineLabelPicker extends StatelessWidget {
  const InlineLabelPicker({
    required this.token,
    required this.labels,
    required this.onCreate,
    required this.onPick,
    super.key,
  });

  /// What has been typed after the `#`.
  final String token;

  /// The labels the core matched to a token, in its order.
  final List<Label> labels;

  final ValueChanged<String> onCreate;
  final ValueChanged<Label> onPick;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: EdgeInsets.zero,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 280, maxHeight: 220),
        child: ListView(
          shrinkWrap: true,
          children: [
            if (token.isNotEmpty)
              ListTile(
                key: const Key('create-label'),
                dense: true,
                leading: const Icon(Icons.add),
                title: Text('Create "$token"'),
                onTap: () => onCreate(token),
              ),
            for (final label in labels)
              ListTile(
                key: Key('pick-${label.id}'),
                dense: true,
                leading: const Icon(Icons.label_outline),
                title: Text(label.name),
                onTap: () => onPick(label),
              ),
          ],
        ),
      ),
    );
  }
}
