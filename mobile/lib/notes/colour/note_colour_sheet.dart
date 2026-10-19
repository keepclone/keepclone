import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/core_bindings.dart';
import 'note_palette.dart';

/// Sends [colour], what a note stores (a swatch's value, or null for
/// Default), wherever the sheet's opener sends it, and answers whether
/// it took.
typedef NoteColourChosen = Future<bool> Function(String? colour);

/// Opens the palette with [selected]'s tile ticked, and reports every
/// tap to [onChosen]: Default for null, a swatch for one of Keep's
/// eleven, and no tile for any other colour.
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
  required NoteColour? selected,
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

  final NoteColour? selected;
  final NoteColourChosen onChosen;

  @override
  State<_NoteColourSheet> createState() => _NoteColourSheetState();
}

class _NoteColourSheetState extends State<_NoteColourSheet> {
  late NoteColour? _selected = widget.selected;

  /// Ticks [tile] — null for Default — and reports what it stores.
  Future<void> _choose(NoteColour? tile, String? colour) async {
    setState(() => _selected = tile);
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

  /// Whether the tile of the swatch at [index] is ticked. A colour from
  /// outside the eleven ticks no tile, and the core has already matched
  /// a swatch written in any case.
  bool _isTicked(int index) => switch (_selected) {
    NoteColour_Swatch(index: final ticked) => ticked == index,
    _ => false,
  };

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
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
                  _SwatchTile(
                    name: 'Default',
                    surface: null,
                    selected: _selected == null,
                    onTap: () => unawaited(_choose(null, null)),
                  ),
                  for (final (index, swatch) in NotePaletteTheme.of(
                    context,
                  ).indexed)
                    _SwatchTile(
                      name: swatch.name,
                      // Painted in the brightness the app is in, so the
                      // tile shows what the note will look like. What it
                      // reports is the swatch's value, the colour's
                      // identity and the only thing stored.
                      surface: NotePalette.swatchPaint(
                        swatch,
                        brightness,
                      ).surface,
                      selected: _isTicked(index),
                      onTap: () => unawaited(
                        _choose(
                          NoteColour.swatch(
                            index: index,
                            light: swatch.light,
                            dark: swatch.dark,
                          ),
                          swatch.value,
                        ),
                      ),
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
class _SwatchTile extends StatelessWidget {
  const _SwatchTile({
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
