import 'dart:async';

import 'package:flutter/material.dart';

import 'note_palette.dart';

/// Sends [colour] wherever the sheet's opener sends it, and answers
/// whether it took.
typedef NoteColourChosen = Future<bool> Function(String? colour);

/// Opens the palette with [selected] ticked, and reports every tap to
/// [onChosen].
///
/// **It applies live and stays open**, which is Keep's behaviour and the
/// reason the sheet reports rather than pops: choosing a colour is a
/// comparison, and a sheet that closed on the first tap would make the
/// person reopen it to see the next one against the notes.
///
/// **A choice [onChosen] answers false closes it**, so the opener's
/// sentence saying why is not drawn under it. Only while it is still
/// the top route: one already put away, or under something opened
/// since, closes nothing, and two refusals close it once.
///
/// It takes a colour and reports a choice rather than reaching for a
/// note, so the list's selection bar applies what it reports to every
/// selected note, and the editor can open the same sheet over one.
///
/// A modal sheet and not a route: the list stays visible under it, so
/// it does not pause the view.
Future<void> showNoteColourSheet(
  BuildContext context, {
  required String? selected,
  required NoteColourChosen onChosen,
}) {
  return showModalBottomSheet<void>(
    context: context,
    builder: (context) =>
        _NoteColourSheet(selected: selected, onChosen: onChosen),
  );
}

/// `Default` and the eleven swatches, in the palette's order, with the
/// current one ticked.
///
/// The choice is held here as well as reported, because the sheet stays
/// up: it shows the tick moving without waiting for the notes to come
/// back through a view it does not read.
class _NoteColourSheet extends StatefulWidget {
  const _NoteColourSheet({required this.selected, required this.onChosen});

  final String? selected;
  final NoteColourChosen onChosen;

  @override
  State<_NoteColourSheet> createState() => _NoteColourSheetState();
}

class _NoteColourSheetState extends State<_NoteColourSheet> {
  late String? _selected = widget.selected;

  Future<void> _choose(String? colour) async {
    setState(() => _selected = colour);
    final took = await widget.onChosen(colour);
    if (took || !mounted) {
      return;
    }
    // A popped route stays mounted through its exit animation, and is
    // no longer current from the pop on.
    if (ModalRoute.of(context)?.isCurrent ?? false) {
      Navigator.of(context).pop();
    }
  }

  /// Whether [value] is the colour the notes are wearing.
  ///
  /// Compared without regard to case for the reason the palette matches
  /// that way: a note carrying a lower-case hex is wearing that swatch,
  /// and a sheet that ticked nothing would invite a person to "fix" a
  /// colour that is already right.
  bool _isSelected(String? value) {
    final selected = _selected;
    if (value == null || selected == null) return value == selected;
    return value.toUpperCase() == selected.toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).colorScheme.brightness;
    return SafeArea(
      child: SingleChildScrollView(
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
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
              child: Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  _Swatch(
                    name: 'Default',
                    surface: null,
                    selected: _isSelected(null),
                    onTap: () => unawaited(_choose(null)),
                  ),
                  for (final swatch in NotePalette.swatches)
                    _Swatch(
                      name: swatch.name,
                      // Painted in the brightness the app is in, so the
                      // tile shows what the note will look like. What it
                      // reports is the light value, which is the colour's
                      // identity and the only thing stored.
                      surface: NotePalette.surfaceOf(swatch.value, brightness),
                      selected: _isSelected(swatch.value),
                      onTap: () => unawaited(_choose(swatch.value)),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One tile: a colour, or the absence of one.
///
/// The name is the tooltip and the semantics label both, because the
/// tile says what it is in colour alone and a colour is not something
/// every person can read.
class _Swatch extends StatelessWidget {
  const _Swatch({
    required this.name,
    required this.surface,
    required this.selected,
    required this.onTap,
  });

  final String name;

  /// What this tile paints, or null for `Default`, which paints nothing
  /// and says so with an icon.
  final Color? surface;

  final bool selected;
  final VoidCallback onTap;

  static const _size = 48.0;

  @override
  Widget build(BuildContext context) {
    final colours = Theme.of(context).colorScheme;
    return Tooltip(
      message: name,
      child: Semantics(
        label: name,
        selected: selected,
        button: true,
        child: InkWell(
          onTap: onTap,
          customBorder: const CircleBorder(),
          child: Container(
            width: _size,
            height: _size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: surface,
              border: Border.all(
                color: selected ? colours.onSurface : colours.outline,
                width: selected ? 2 : 1,
              ),
            ),
            child: Icon(
              selected
                  ? Icons.check
                  : surface == null
                  ? Icons.format_color_reset_outlined
                  : null,
              color: colours.onSurface,
            ),
          ),
        ),
      ),
    );
  }
}
