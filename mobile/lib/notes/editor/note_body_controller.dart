import 'package:flutter/material.dart';
import 'package:keepclone/core/core_bindings.dart';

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

  /// Whether the input method is holding a region of this field.
  ///
  /// While it is, nothing may be written: Android restarts the IME when
  /// the framework moves an open composing region, and a restarted IME
  /// throws away what was being composed
  /// (`mobile/doc/architecture/editor.md`).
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

  /// Writes the core's text and caret in one value.
  ///
  /// **`TextEditingController.text` is never assigned in this slice**:
  /// its setter clears the composing range, which is always a composing
  /// change and therefore always an IME restart. Going through `value`
  /// keeps the range this controller's to decide.
  void writeValue(String text, int caretUnits) {
    _fromCore = true;
    try {
      value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(
          offset: caretUnits.clamp(0, text.length),
        ),
        // Dropped deliberately: the region named characters in a text
        // that is no longer there. Nothing is written while a region is
        // open, so by here there is none to keep.
        composing: TextRange.empty,
      );
    } finally {
      _fromCore = false;
    }
  }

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
