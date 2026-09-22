import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../core/core_bindings.dart';
import '../theme/card_text_styles.dart';

/// How much of a preview a card has room for.
///
/// **A text note's budget is wrapped lines and a checklist's is items.**
/// That is Keep's own rule, observed: an item that wraps still counts as
/// one, and wraps to at most [maxItemLines] before it ellipses.
class CardPreviewBounds {
  const CardPreviewBounds({required this.maxLines, required this.maxItemLines});

  /// Wrapped lines of a text note, or items of a checklist.
  final int maxLines;

  /// Wrapped lines one checklist item may take.
  final int maxItemLines;
}

/// One row of a drawn preview, and everything about it that was
/// measured.
class CardPreviewRow {
  const CardPreviewRow({
    required this.span,
    required this.height,
    required this.maxLines,
    this.box = false,
    this.indented = false,
  });

  /// The styled text of this row, ready to draw and already measured.
  final InlineSpan span;

  /// How tall the row lays out, which is the taller of its text and the
  /// box beside it — the arithmetic a `Row` starting its children at the
  /// top does.
  final double height;

  /// How many wrapped lines this row may take before it ellipses.
  final int maxLines;

  /// Whether an empty checkbox stands in front of it.
  final bool box;

  /// Whether it is nested one level under the item above it.
  final bool indented;
}

/// Which rows a card draws for a preview, how many lines each may take,
/// and how tall the whole of it is.
///
/// **This is the one description of the preview.** `NoteCardMetrics`
/// sums these heights to say how tall a card will be before it exists,
/// and `CardPreviewView` draws these rows — so the two cannot disagree
/// about the preview, which is the failure a card described twice risks.
/// The rest of the card is still described twice.
///
/// It measures with a [TextPainter] configured exactly the way the
/// [Text] that draws it is, which is what keeps the prediction exact.
///
/// **Nothing here cuts a body.** The core already answered which lines,
/// which runs, how many items are ticked and whether anything was
/// dropped; what is left is the row plan and the height arithmetic.
class CardPreviewPlan {
  const CardPreviewPlan({
    required this.rows,
    required this.height,
    required this.boxColumn,
    required this.boxGap,
    required this.boxGlyph,
    required this.indentStep,
  });

  /// What [preview] draws as, inside [width], under [bounds].
  ///
  /// [showsCheckboxes] is the card's own flag and not the preview's:
  /// which plan a note draws under is the core's answer.
  ///
  /// [base] is the style the card's body text is drawn at, which every
  /// run is styled relative to: a heading is [cardHeadingStyleFor] over
  /// it, and a bold run is a weight over it. [textScaler] and
  /// [textDirection] are the rendering context's, for the same reason.
  factory CardPreviewPlan.measure(
    CardPreview preview, {
    required bool showsCheckboxes,
    required CardPreviewBounds bounds,
    required TextStyle? base,
    required double width,
    required TextScaler textScaler,
    required TextDirection textDirection,
  }) {
    // Material's own `bodyMedium`, for a theme that carries no sizes at
    // all.
    final bodyFontSize = base?.fontSize ?? 14.0;
    final measure = _Measure(
      width: width,
      textScaler: textScaler,
      textDirection: textDirection,
    );
    final boxColumn = cardScaledToBody(cardCheckboxColumn, bodyFontSize);
    final boxGap = cardScaledToBody(cardCheckboxGap, bodyFontSize);
    final boxGlyph = cardScaledToBody(cardCheckboxGlyph, bodyFontSize);
    final rows = showsCheckboxes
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
    return CardPreviewPlan(
      rows: List.unmodifiable(rows),
      height: rows.fold(0.0, (total, row) => total + row.height),
      boxColumn: boxColumn,
      boxGap: boxGap,
      boxGlyph: boxGlyph,
      indentStep: boxColumn + boxGap,
    );
  }

  final List<CardPreviewRow> rows;

  /// What the rows come to, which is what the card's preview costs it.
  final double height;

  /// The column a box stands in, the gap after it, the box itself, and
  /// how far one level of nesting insets a row — all at the card's own
  /// body size, so the widget insets by exactly what was measured.
  final double boxColumn;
  final double boxGap;
  final double boxGlyph;
  final double indentStep;
}

/// A text note draws as **one row**: the whole preview as a single span
/// with a line break between its lines.
///
/// One `TextPainter` for the lot, and `maxLines` spends the budget and
/// draws the ellipsis without anything here counting lines.
List<CardPreviewRow> _textRows(
  CardPreview preview, {
  required CardPreviewBounds bounds,
  required TextStyle? base,
  required double bodyFontSize,
  required _Measure measure,
}) {
  final children = <InlineSpan>[];
  for (final line in preview.lines) {
    if (children.isNotEmpty) children.add(const TextSpan(text: '\n'));
    children.add(_lineSpan(line, bodyFontSize: bodyFontSize));
  }
  // An untouched note keeps one empty line, rather than losing the row
  // and making an empty card a different height from a one-word one.
  final span = children.isEmpty
      ? TextSpan(text: '', style: base)
      : TextSpan(children: children, style: base);
  return [
    CardPreviewRow(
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

/// A checklist draws one row per item the core handed over, then the two
/// rows that say what is not shown.
List<CardPreviewRow> _checklistRows(
  CardPreview preview, {
  required CardPreviewBounds bounds,
  required TextStyle? base,
  required double bodyFontSize,
  required _Measure measure,
  required double boxColumn,
  required double boxGap,
  required double boxGlyph,
}) {
  final rows = <CardPreviewRow>[];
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
      CardPreviewRow(
        // What a `Row` starting its children at the top comes to. A card
        // floors an item at its box and not at the editor's 48dp row:
        // Google Keep's own list stands its items 21.33dp apart against
        // the 48dp it gives them in the note, measured off a Galaxy S23
        // frame at 3px = 1dp. A checklist card is a preview, and the
        // taller row exists to make a control pressable.
        height: math.max(boxGlyph, text),
        span: span,
        maxLines: bounds.maxItemLines,
        box: true,
        indented: line.indented,
      ),
    );
  }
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
CardPreviewRow _extraRow(
  String text, {
  required TextStyle? base,
  required _Measure measure,
}) {
  final span = TextSpan(text: text, style: base);
  return CardPreviewRow(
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
  final style = cardHeadingStyleFor(line.heading, bodyFontSize: bodyFontSize);
  if (line.runs.isEmpty) return TextSpan(text: '', style: style);
  return TextSpan(
    style: style,
    children: [
      for (final run in line.runs)
        TextSpan(text: run.text, style: _styleOf(run)),
    ],
  );
}

/// What a run changes about the text around it, or nothing when it
/// changes nothing.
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
