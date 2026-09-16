import 'package:flutter/material.dart';

/// Bottom sheet for picking one of a closed set of values.
///
/// Returns the chosen value, or null when dismissed without choosing --
/// which every caller has to treat as "change nothing", since dismissing is
/// how a user backs out.
///
/// A closed set rather than free entry is what makes every setting on this
/// screen valid by construction: there is nothing to validate, and no way to
/// ask for a value that would do damage.
Future<T?> showChoiceSheet<T>(
  BuildContext context, {
  required String title,
  required List<T> choices,
  required T selected,
  required String Function(T choice) labelOf,
}) {
  return showModalBottomSheet<T>(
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
                title,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
          ),
          RadioGroup<T>(
            groupValue: selected,
            onChanged: (value) => Navigator.of(context).pop(value),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final choice in choices)
                  RadioListTile<T>(value: choice, title: Text(labelOf(choice))),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}
