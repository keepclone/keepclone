import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../domain/label_entry.dart';
import '../../../domain/note_list_item.dart';
import '../widgets/note_card.dart';

/// How tall a [NoteCard] will be, worked out before the card is built.
///
/// The list packs its cards from heights rather than discovering them as it
/// scrolls (`frontend/doc/architecture/notes-list.md`), and this is where
/// those heights come from. It walks the card's rows in the order the widget
/// draws them — marker and title, the gap, the preview, the label strip —
/// measuring each run of text with a [TextPainter] configured the way the
/// [Text] above it is, and taking every fixed number from
/// [NoteCardGeometry] so that neither description can move without the
/// other.
///
/// **The prediction is a tested contract**, not an estimate:
/// `test/notes/note_card_metrics_test.dart` builds the real card over a
/// matrix of content and asserts the two agree exactly. A tolerance there
/// would hide the next drift as well as this one.
///
/// One instance is good for one column width, text scale and theme. It
/// memoizes what it has already measured, so an edit to one note re-measures
/// that note and not the account.
class NoteCardMetrics {
  NoteCardMetrics({
    required this.columnWidth,
    required this.textScaler,
    required this.textDirection,
    required this.titleStyle,
    required this.previewStyle,
    required this.labelStyle,
  });

  /// The metrics for cards of [columnWidth] as [context] would render them.
  ///
  /// Resolves the three styles the way [Text] does, accessibility bold
  /// included: a card that renders bold is a card whose height changed, and
  /// a prediction that missed it would leave the list overlapping.
  factory NoteCardMetrics.of(
    BuildContext context, {
    required double columnWidth,
  }) {
    final textTheme = Theme.of(context).textTheme;
    final bold = MediaQuery.boldTextOf(context);
    return NoteCardMetrics(
      columnWidth: columnWidth,
      textScaler: MediaQuery.textScalerOf(context),
      textDirection: Directionality.of(context),
      titleStyle: _applyBold(textTheme.titleMedium, bold),
      previewStyle: _applyBold(textTheme.bodyMedium, bold),
      labelStyle: _applyBold(textTheme.labelMedium, bold),
    );
  }

  final double columnWidth;
  final TextScaler textScaler;
  final TextDirection textDirection;
  final TextStyle? titleStyle;
  final TextStyle? previewStyle;
  final TextStyle? labelStyle;

  /// Heights already worked out, against the content that produced them.
  ///
  /// It grows with the notes this instance has been asked about and is
  /// dropped whole whenever the column width, the text scale or the theme
  /// moves, which is what replaces the instance.
  final Map<_MeasuredCard, double> _measured = {};

  /// Whether [other] would answer everything this instance already has.
  ///
  /// What lets a recompute keep the memo. A fresh instance costs nothing to
  /// build — no measuring happens until it is asked something — so the
  /// caller builds one, asks this, and keeps whichever of the two already
  /// remembers the account.
  bool measuresLike(NoteCardMetrics other) =>
      columnWidth == other.columnWidth &&
      textScaler == other.textScaler &&
      textDirection == other.textDirection &&
      titleStyle == other.titleStyle &&
      previewStyle == other.previewStyle &&
      labelStyle == other.labelStyle;

  /// What is left of a column once the card's margin and padding are off it:
  /// the width every run of text on the card is laid out across.
  double get contentWidth {
    final taken =
        NoteCardGeometry.margin.horizontal +
        NoteCardGeometry.padding.horizontal;
    return math.max(0, columnWidth - taken);
  }

  /// How tall the card for [item] will be.
  ///
  /// [labels] is what the card will actually draw — already resolved through
  /// the `LabelIndex` and in display order — and [marked] says whether the
  /// attention marker takes its place beside the title. Both change the
  /// height, so both are part of what is remembered.
  double heightOf(
    NoteListItem item, {
    required List<ActiveLabel> labels,
    required bool marked,
  }) {
    final entries = NoteCardGeometry.labelStripEntries(labels);
    final key = (item: item, labels: _lengthPrefixed(entries), marked: marked);
    final remembered = _measured[key];
    if (remembered != null) return remembered;
    final height = _heightOf(item, entries: entries, marked: marked);
    _measured[key] = height;
    return height;
  }

  double _heightOf(
    NoteListItem item, {
    required List<String> entries,
    required bool marked,
  }) {
    final fixed =
        NoteCardGeometry.margin.vertical +
        NoteCardGeometry.padding.vertical +
        NoteCardGeometry.titleGap;
    final strip = entries.isEmpty
        ? 0.0
        : NoteCardGeometry.labelStripGap + _stripHeight(entries);
    final title = _titleRowHeight(item, marked: marked);
    return fixed + title + _previewHeight(item) + strip;
  }

  /// The marker and the title share a row, and the row is as tall as the
  /// taller of them. The marker is a fixed 18 pixels and the title is
  /// unbounded, so past one line the title always wins.
  double _titleRowHeight(NoteListItem item, {required bool marked}) {
    final title = item.note.title.isEmpty ? 'Untitled note' : item.note.title;
    final taken = marked
        ? NoteCardGeometry.markerSize + NoteCardGeometry.markerGap
        : 0.0;
    final width = math.max(0, contentWidth - taken).toDouble();
    final text = _measure(title, style: titleStyle, width: width);
    if (!marked) return text.height;
    return math.max(NoteCardGeometry.markerSize, text.height);
  }

  double _previewHeight(NoteListItem item) {
    final text = _measure(
      item.preview,
      style: previewStyle,
      width: contentWidth,
      maxLines: NoteCardGeometry.previewMaxLines,
      ellipsis: '…',
    );
    return text.height;
  }

  /// The label strip is a [Wrap], so its height is a count of runs.
  ///
  /// Every chip on it holds one line of the same style and is therefore the
  /// same height, which is what lets a run be counted rather than measured.
  double _stripHeight(List<String> entries) {
    final width = contentWidth;
    var runs = 1;
    var runWidth = 0.0;
    var chipHeight = 0.0;
    for (final entry in entries) {
      final chip = _chipSize(entry);
      chipHeight = math.max(chipHeight, chip.height);
      if (runWidth == 0) {
        runWidth = chip.width;
        continue;
      }
      final extended = runWidth + NoteCardGeometry.labelGap + chip.width;
      if (extended > width) {
        runs++;
        runWidth = chip.width;
      } else {
        runWidth = extended;
      }
    }
    return runs * chipHeight + (runs - 1) * NoteCardGeometry.labelGap;
  }

  /// One chip, never wider than the column: a chip whose name does not fit
  /// fades its label rather than pushing the strip out.
  Size _chipSize(String entry) {
    final label = _measure(
      entry,
      style: labelStyle,
      width: double.infinity,
      maxLines: 1,
    );
    final natural = NoteCardGeometry.labelChipSize(label);
    return Size(math.min(natural.width, contentWidth), natural.height);
  }

  Size _measure(
    String text, {
    required TextStyle? style,
    required double width,
    int? maxLines,
    String? ellipsis,
  }) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: textDirection,
      textScaler: textScaler,
      maxLines: maxLines,
      ellipsis: ellipsis,
    )..layout(maxWidth: width);
    final size = painter.size;
    painter.dispose();
    return size;
  }
}

/// Everything one measurement depended on.
///
/// **The content itself, and never a stamp standing in for it.** This was
/// keyed on the note's id and `updatedAt`, which reads like the note's
/// content version and is not one: typing into a body writes the *document*
/// row and deliberately leaves the note row alone
/// (`frontend/doc/architecture/editor.md`). A card measured before the body
/// was typed kept that height, and the note overflowed its tile by every
/// line the user had since added.
///
/// [NoteListItem] is a value, so this compares by content and costs a
/// reference rather than a copy of the text.
typedef _MeasuredCard = ({NoteListItem item, String labels, bool marked});

/// The entries as one string that no other set of entries can produce.
///
/// Length-prefixed rather than joined on a separator, because a label name
/// may hold any character a user can type and a separator one of them
/// contains would make two different strips share a cached height.
String _lengthPrefixed(List<String> entries) {
  final buffer = StringBuffer();
  for (final entry in entries) {
    buffer.write(entry.length);
    buffer.write(':');
    buffer.write(entry);
  }
  return buffer.toString();
}

TextStyle? _applyBold(TextStyle? style, bool bold) {
  if (!bold) return style;
  return style?.merge(const TextStyle(fontWeight: FontWeight.bold));
}
