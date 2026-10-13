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

  /// Paints `value.text` with the core's marks, and the region the
  /// input method is composing underlined over them.
  ///
  /// The runs are the core's and the text is the field's, and between a
  /// keystroke and the core's answer those two disagree for one turn of
  /// the event loop. Rather than assert, the runs are **clipped to the
  /// text and the remainder left unstyled**: a character briefly plain
  /// instead of bold is a frame nobody sees, where a length mismatch
  /// inside a `TextSpan` is a crash everybody does.
  ///
  /// The composing underline is the framework's to draw in the default
  /// controller, and overriding this method drops it; so it is drawn
  /// here, where `withComposing` asks for it (a focused, editable field)
  /// and the region is valid for the text. It is **added** to what a
  /// character carries rather than merged over it, as the framework
  /// does: a merge replaces a checked row's strikethrough.
  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final spans = _runSpans(context, style);
    final drawn = withComposing && value.isComposingRangeValid
        ? _underlined(spans, value.composing)
        : spans;
    return TextSpan(style: style, children: drawn);
  }

  List<TextSpan> _runSpans(BuildContext context, TextStyle? style) {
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
    return children;
  }

  /// The spans cut at the region's ends, the part inside it underlined.
  ///
  /// Each span's style is resolved against the field's base style —
  /// `styleForRun` starts from it, and the remainder is it — so the
  /// decoration read here is the one the character is drawn with. Every
  /// run keeps the base's decoration, whatever marks or heading it
  /// carries, so a ticked row's strikethrough stays under the composing
  /// underline on every character.
  static List<TextSpan> _underlined(List<TextSpan> spans, TextRange region) {
    final drawn = <TextSpan>[];
    var start = 0;
    for (final span in spans) {
      drawn.addAll(_cut(span, region.start - start, region.end - start));
      start += span.text!.length;
    }
    return drawn;
  }

  /// One span, underlined from `from` to `to` in its own units, which
  /// may lie outside it.
  static Iterable<TextSpan> _cut(TextSpan span, int from, int to) sync* {
    final text = span.text!;
    final start = from.clamp(0, text.length);
    final end = to.clamp(start, text.length);
    if (start == end) {
      yield span;
      return;
    }
    if (start > 0) {
      yield TextSpan(text: text.substring(0, start), style: span.style);
    }
    yield TextSpan(
      text: text.substring(start, end),
      style: _withUnderline(span.style),
    );
    if (end < text.length) {
      yield TextSpan(text: text.substring(end), style: span.style);
    }
  }

  static TextStyle _withUnderline(TextStyle? style) {
    final decoration = TextDecoration.combine([
      ?style?.decoration,
      TextDecoration.underline,
    ]);
    return (style ?? const TextStyle()).copyWith(decoration: decoration);
  }

  int _endOfRun(String text, int unit, int scalars) {
    final within = unitsBefore(text.substring(unit), scalars);
    return (unit + within).clamp(unit, text.length);
  }
}

/// One run's style over the field's `base`: the line's heading, then
/// the character's marks.
///
/// The decoration is the base's, with the run's underline **added** to
/// it: a ticked row's base carries its strikethrough, and every
/// character of the row is drawn struck, an underlined word and a
/// heading line included. The heading's merge brings its size, weight,
/// spacing, height, family and colour, but not its decoration: the
/// theme's text styles carry a decoration of none, which a plain merge
/// would put in place of the strike.
///
/// Public so the controller's tests can name the style a run is drawn
/// with.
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
        decoration: _decorationOf(base, run),
      );
}

/// The base's decoration with the run's underline added. Null where
/// the base sets no decoration and the run is not underlined, which
/// keeps what the merge gave.
TextDecoration? _decorationOf(TextStyle? base, StyledRun run) => run.underline
    ? TextDecoration.combine([?base?.decoration, TextDecoration.underline])
    : base?.decoration;
