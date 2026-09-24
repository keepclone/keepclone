import 'package:flutter/material.dart';
import 'package:keepclone/core/core_bindings.dart';

import 'input/composing_region.dart';
import 'input/note_text.dart';
import 'input/scalar_offsets.dart';

/// The body's controller: the core's marks painted over the field's
/// text, and the one place a value is written.
///
/// It decides nothing. What it owns is the two things a
/// `TextEditingController` gets wrong on its own — painting runs that
/// are a turn of the event loop out of date, and writing a value
/// without destroying a composition.
class NoteBodyController extends TextEditingController {
  /// The core's runs, as of the last note this controller was shown.
  /// What paints the field; never what decides its text.
  List<StyledRun> _runs = const [];

  /// True while the **shell** is driving this controller rather than
  /// the platform, so a listener mapping values to operations does not
  /// map the core's own answer back into more operations.
  ///
  /// It covers a repaint as well as a write: [showRuns] notifies too,
  /// and a listener that read that notification as a reported value
  /// would see the caret move from nowhere (-1) to somewhere and end
  /// the typing undo step on every mark.
  var _fromCore = false;

  bool get isWritingFromCore => _fromCore;

  /// Whether the input method is holding a region of this field — a
  /// word it has not finished, whose return or backspace is its own.
  bool get isComposing => value.composing.isValid;

  /// Repaints with the core's marks, changing no text and no selection.
  ///
  /// Bold over a selection changes the spans and not the body, so this
  /// is the whole of what a mark does to the field: no value write, no
  /// push to the platform, and the selection stays where it was.
  void showRuns(List<StyledRun> runs) {
    _runs = runs;
    _fromCore = true;
    try {
      notifyListeners();
    } finally {
      _fromCore = false;
    }
  }

  /// Writes the core's text and caret in one value, and the input
  /// method's open region with it where its characters still stand.
  ///
  /// **`TextEditingController.text` is never assigned in this slice**:
  /// its setter clears the composing range, which is always a composing
  /// change and therefore always an IME restart. Going through `value`
  /// keeps the range this controller's to decide.
  ///
  /// The region is carried through this field's own change
  /// ([carriedRegion]) unless [composing] says where it goes: a
  /// checklist row's is carried through the whole body, because the
  /// field is kept by its line.
  ///
  /// **A region the caret does not touch is written as none.** The
  /// caret comes from the core's anchor and the region from a diff of
  /// two texts, and where a word stands twice the diff can carry the
  /// region onto the copy the person is not typing in.
  void writeValue(String text, int caretUnits, {TextRange? composing}) {
    final caret = caretUnits.clamp(0, text.length);
    final region =
        composing ??
        carriedRegion(value.composing, before: value.text, after: text);
    _fromCore = true;
    try {
      value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: caret),
        composing: _touches(region, caret) ? region : TextRange.empty,
      );
    } finally {
      _fromCore = false;
    }
  }

  static bool _touches(TextRange region, int caret) =>
      region.isValid && region.start <= caret && caret <= region.end;

  /// Paints `value.text` with the core's marks.
  ///
  /// The runs are the core's and the text is the field's, and between a
  /// keystroke and the core's answer those two disagree for one turn of
  /// the event loop. Rather than assert, the runs are **clipped to the
  /// text and the remainder left unstyled**: a character briefly plain
  /// instead of bold is a frame nobody sees, where a length mismatch
  /// inside a `TextSpan` is a crash everybody does.
  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final text = value.text;
    final children = <TextSpan>[];
    var unit = 0;
    for (final run in _runs) {
      if (unit >= text.length) {
        break;
      }
      final end = _endOfRun(text, unit, run.scalars);
      if (end > unit) {
        children.add(
          TextSpan(
            text: text.substring(unit, end),
            style: styleForRun(context, style, run),
          ),
        );
      }
      unit = end;
    }
    if (unit < text.length) {
      children.add(TextSpan(text: text.substring(unit), style: style));
    }
    return TextSpan(style: style, children: children);
  }

  int _endOfRun(String text, int unit, int scalars) {
    final within = unitsBefore(text.substring(unit), scalars);
    return (unit + within).clamp(unit, text.length);
  }
}

/// One run's style: the line's heading, then the character's marks.
///
/// Public because the title field paints the same heading scale and the
/// markup toolbar shows what is on under the caret.
TextStyle? styleForRun(BuildContext context, TextStyle? base, StyledRun run) {
  final text = Theme.of(context).textTheme;
  final heading = switch (run.heading) {
    Heading.one => text.headlineSmall,
    Heading.two => text.titleMedium,
    Heading.none => null,
  };
  return (base ?? const TextStyle())
      .merge(heading)
      .copyWith(
        fontWeight: run.bold ? FontWeight.bold : null,
        fontStyle: run.italic ? FontStyle.italic : null,
        decoration: run.underline ? TextDecoration.underline : null,
      );
}
