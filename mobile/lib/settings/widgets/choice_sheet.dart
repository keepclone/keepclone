import 'package:flutter/material.dart';

/// A bottom sheet for picking one of a few values, shared by the three
/// rows of the settings screen.
///
/// Returns the chosen value, or null when dismissed without choosing,
/// which every caller treats as "change nothing": dismissing is how a
/// person backs out. The menu is the shell's; whether a value is
/// allowed is the core's, which answers `OutOfRange` for one it would
/// not take.
Future<T?> showChoiceSheet<T>(
  BuildContext context, {
  required String title,
  required List<T> choices,
  required T? selected,
  required String Function(T choice) labelOf,
}) {
  return showModalBottomSheet<T>(
    context: context,
    builder: (context) => SafeArea(
      child: _ChoiceList<T>(
        title: title,
        choices: choices,
        selected: selected,
        labelOf: labelOf,
      ),
    ),
  );
}

class _ChoiceList<T> extends StatelessWidget {
  const _ChoiceList({
    required this.title,
    required this.choices,
    required this.selected,
    required this.labelOf,
  });

  final String title;
  final List<T> choices;
  final T? selected;
  final String Function(T choice) labelOf;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(title, style: Theme.of(context).textTheme.titleMedium),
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
    );
  }
}
