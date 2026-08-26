import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../domain/note_preview.dart';
import '../checked_items_label.dart';
import '../note_text_styles.dart';

/// How much of a preview a card has room for.
///
/// **A text note's budget is wrapped lines and a checklist's is items.** That
/// is Keep's own rule, observed: an item that wraps still counts as one, and
/// wraps to at most [maxItemLines] before it ellipses.
class NotePreviewBounds {
  const NotePreviewBounds({
    required this.maxLines,
    required this.maxItemLines,
    required this.showsExtras,
  });

  /// Wrapped lines of a text note, or items of a checklist.
  final int maxLines;

  /// Wrapped lines one checklist item may take.
  final int maxItemLines;

  /// Whether the two rows past the items are drawn: the one saying items
  /// were dropped, and the one counting the ticked ones.
  ///
  /// False where the card's box is fixed and a row it cannot fit would
  /// overflow rather than truncate (`presentation/trash/`).
  final bool showsExtras;
}

/// One row of a drawn preview, and everything about it that was measured.
class PreviewRow {
  const PreviewRow({
    required this.span,
    required this.height,
    required this.maxLines,
    this.box = false,
    this.indented = false,
  });

  /// The styled text of this row, ready to draw and already measured.
  final InlineSpan span;

  /// How tall the row lays out, which is the taller of its text and the box
  /// beside it — the arithmetic a `Row` starting its children at the top
  /// does.
  final double height;

  /// How many wrapped lines this row may take before it ellipses.
  final int maxLines;

  /// Whether an empty checkbox stands in front of it.
  final bool box;

  /// Whether it is nested one level under the item above it.
  final bool indented;
}

/// Which rows a card draws for a preview, how many lines each may take, and
/// how tall the whole of it is.
///
/// **This is the one description of the preview.** `NoteCardMetrics` sums
/// these heights to say how tall a card will be before it exists, and
/// `NotePreviewView` draws these rows — so the two cannot disagree about the
/// preview, which is the failure `ADR-0031` says a card being described
/// twice risks. The rest of the card is still described twice.
///
/// It measures with a [TextPainter] configured exactly the way the [Text]
/// that draws it is, which is what keeps the prediction exact.
class NotePreviewPlan {
  const NotePreviewPlan({
    required this.rows,
    required this.height,
    required this.boxColumn,
    required this.boxGap,
    required this.boxGlyph,
    required this.indentStep,
  });

  /// What [preview] draws as, inside [width], under [bounds].
  ///
  /// [base] is the style the card's body text is drawn at, which every run
  /// is styled relative to: a heading is [noteHeadingStyleFor] over it, and a
  /// bold run is a weight over it. [textScaler] and [textDirection] are the
  /// rendering context's, for the same reason.
  factory NotePreviewPlan.measure(
    NotePreview preview, {
    required NotePreviewBounds bounds,
    required TextStyle? base,
    required double width,
    required TextScaler textScaler,
    required TextDirection textDirection,
  }) {
    // Material's own `bodyMedium`, for a theme that has not been localised
    // and therefore carries no sizes at all
    // (`frontend/doc/architecture/editor-screen.md`).
    final bodyFontSize = base?.fontSize ?? 14.0;
    final measure = _Measure(
      width: width,
      textScaler: textScaler,
      textDirection: textDirection,
    );
    final boxColumn = noteScaledToBody(noteCheckboxColumn, bodyFontSize);
    final boxGap = noteScaledToBody(noteCheckboxGap, bodyFontSize);
    final boxGlyph = noteScaledToBody(noteCheckboxGlyph, bodyFontSize);
    final rows = preview.showsCheckboxes
        ? _checklistRows(
            preview,
            bounds: bounds,
            base: base,
            bodyFontSize: bodyFontSize,
            measure: measure,
            boxColumn: boxColumn,
            boxGap: boxGap,
            boxGlyph: boxGlyph,
          )
        : _textRows(
            preview,
            bounds: bounds,
            base: base,
            bodyFontSize: bodyFontSize,
            measure: measure,
          );
    return NotePreviewPlan(
      rows: List.unmodifiable(rows),
      height: rows.fold(0.0, (total, row) => total + row.height),
      boxColumn: boxColumn,
      boxGap: boxGap,
      boxGlyph: boxGlyph,
      indentStep: boxColumn + boxGap,
    );
  }

  final List<PreviewRow> rows;

  /// What the rows come to, which is what the card's preview costs it.
  final double height;

  /// The column a box stands in, the gap after it, the box itself, and how
  /// far one level of nesting insets a row — all at the card's own body
  /// size, so the widget insets by exactly what was measured.
  final double boxColumn;
  final double boxGap;
  final double boxGlyph;
  final double indentStep;
}

/// A text note draws as **one row**: the whole preview as a single span with
/// a line break between its lines.
///
/// One `TextPainter` for the lot, and `maxLines` spends the budget and draws
/// the ellipsis without anything here counting lines.
List<PreviewRow> _textRows(
  NotePreview preview, {
  required NotePreviewBounds bounds,
  required TextStyle? base,
  required double bodyFontSize,
  required _Measure measure,
}) {
  final children = <InlineSpan>[];
  for (final line in preview.lines) {
    if (children.isNotEmpty) children.add(const TextSpan(text: '\n'));
    children.add(_lineSpan(line, bodyFontSize: bodyFontSize));
  }
  // An untouched note keeps the one empty line its card has always drawn,
  // rather than losing the row and changing every card's height.
  final span = children.isEmpty
      ? TextSpan(text: '', style: base)
      : TextSpan(children: children, style: base);
  return [
    PreviewRow(
      span: span,
      maxLines: bounds.maxLines,
      height: measure.heightOf(
        span,
        width: measure.width,
        maxLines: bounds.maxLines,
      ),
    ),
  ];
}

/// A checklist draws one row per stored item, then the two rows that say
/// what is not shown.
List<PreviewRow> _checklistRows(
  NotePreview preview, {
  required NotePreviewBounds bounds,
  required TextStyle? base,
  required double bodyFontSize,
  required _Measure measure,
  required double boxColumn,
  required double boxGap,
  required double boxGlyph,
}) {
  final rows = <PreviewRow>[];
  final drawn = math.min(preview.lines.length, bounds.maxLines);
  final indentStep = boxColumn + boxGap;
  for (final line in preview.lines.take(drawn)) {
    final span = TextSpan(
      children: [_lineSpan(line, bodyFontSize: bodyFontSize)],
      style: base,
    );
    final indent = line.indented ? indentStep : 0.0;
    final text = measure.heightOf(
      span,
      width: math.max(0.0, measure.width - indent - boxColumn - boxGap),
      maxLines: bounds.maxItemLines,
    );
    rows.add(
      PreviewRow(
        span: span,
        // What a `Row` starting its children at the top comes to, and the
        // one checklist figure a card does *not* take from the editor: a
        // card floors an item at its box and not at `noteBoxedLineMinHeight`
        // (`../note_editor/note_editor_style.dart`). Google Keep's own list
        // stands its items 21.33dp apart against the 48dp it gives them in
        // the note, measured off a Galaxy S23 frame at 3px = 1dp — a
        // checklist card is a preview, and the row exists to make a control
        // pressable.
        height: math.max(boxGlyph, text),
        maxLines: bounds.maxItemLines,
        box: true,
        indented: line.indented,
      ),
    );
  }
  if (!bounds.showsExtras) return rows;
  if (preview.truncated || drawn < preview.lines.length) {
    rows.add(_extraRow('…', base: base, measure: measure));
  }
  if (preview.tickedCount > 0) {
    rows.add(
      _extraRow(
        '+${checkedItemsLabel(preview.tickedCount)}',
        base: base,
        measure: measure,
      ),
    );
  }
  return rows;
}

/// A row past the items: no box, no indent, and the full width.
PreviewRow _extraRow(
  String text, {
  required TextStyle? base,
  required _Measure measure,
}) {
  final span = TextSpan(text: text, style: base);
  return PreviewRow(
    span: span,
    maxLines: 1,
    height: measure.heightOf(span, width: measure.width, maxLines: 1),
  );
}

/// One line's runs, under the style the line as a whole carries.
///
/// A heading's own size and weight and nothing else, so the family, the
/// colour and the line height stay the card's.
InlineSpan _lineSpan(PreviewLine line, {required double bodyFontSize}) {
  final level = line.headingLevel;
  final style = level == null
      ? null
      : noteHeadingStyleFor(level, bodyFontSize: bodyFontSize);
  if (line.runs.isEmpty) return TextSpan(text: '', style: style);
  return TextSpan(
    style: style,
    children: [
      for (final run in line.runs)
        TextSpan(text: run.text, style: _styleOf(run)),
    ],
  );
}

/// What a run changes about the text around it, or nothing when it changes
/// nothing.
TextStyle? _styleOf(PreviewRun run) {
  if (!run.bold && !run.italic && !run.underline) return null;
  return TextStyle(
    fontWeight: run.bold ? FontWeight.bold : null,
    fontStyle: run.italic ? FontStyle.italic : null,
    decoration: run.underline ? TextDecoration.underline : null,
  );
}

/// A [TextPainter] configured the way the [Text] that draws the row is.
class _Measure {
  const _Measure({
    required this.width,
    required this.textScaler,
    required this.textDirection,
  });

  final double width;
  final TextScaler textScaler;
  final TextDirection textDirection;

  double heightOf(
    InlineSpan span, {
    required double width,
    required int maxLines,
  }) {
    final painter = TextPainter(
      text: span,
      textDirection: textDirection,
      textScaler: textScaler,
      maxLines: maxLines,
      ellipsis: '…',
    )..layout(maxWidth: width);
    final height = painter.height;
    painter.dispose();
    return height;
  }
}
