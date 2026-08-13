import 'package:flutter/material.dart';

/// Bottom sheet behind the bar's colour button.
///
/// A sheet with nothing to pick in it, because the colour itself is `F014`:
/// where the palette lives is settled here, which of Keep's colours it holds
/// and where one is stored on the record is not. Swatches that did nothing
/// would prejudge both and would be the one placeholder in this editor that
/// looks like a working control.
Future<void> showNoteColourSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    builder: (context) => const _NoteColourSheet(),
  );
}

class _NoteColourSheet extends StatelessWidget {
  const _NoteColourSheet();

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Text(
              'Colour',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 24),
            child: Text('Note colours are not built yet.'),
          ),
        ],
      ),
    );
  }
}
