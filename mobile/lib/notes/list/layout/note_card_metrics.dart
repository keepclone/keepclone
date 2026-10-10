import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../core/core_bindings.dart' as core;
import '../../pictures/attachment_box_plan.dart';
import '../preview/card_preview_plan.dart';
import '../widgets/note_card.dart';

/// How tall a [NoteCard] will be, worked out before the card is built.
///
/// The list packs its cards from heights rather than discovering them as
/// it scrolls (`mobile/doc/architecture/notes-list.md`), and this is
/// where those heights come from. It walks the card's rows in the order
/// the widget draws them — the collage flush with the card's edges, then
/// the title, the gap, the preview and the label strip inside the card's
/// padding — measuring each run of text with a [TextPainter] configured
/// the way the [Text] above it is, and taking every fixed number from
/// [NoteCardGeometry] so that neither description can move without the
/// other.
///
/// **Neither the preview nor the collage is predicted twice: each is
/// planned once here and drawn from that plan.** [planFor] and
/// [attachmentsFor] are what the card is handed, and their heights are
/// what this adds up.
///
/// **A picture's bytes reach none of this.** The collage lays out from
/// the dimensions on the core's own `CardAttachment`, so a card is
/// exactly as tall before a download as after and the prediction never
/// hears about one (ADR-0034).
///
/// **The prediction is a tested contract**, not an estimate:
/// `test/notes/list/note_card_metrics_test.dart` builds the real card
/// over a matrix of content and asserts the two agree exactly. A
/// tolerance there would hide the next drift as well as this one.
///
/// One instance is good for one column width, text scale and theme. It
/// memoizes what it has already measured, so a changed range that
/// replaced one card re-measures that card and not the account.
class NoteCardMetrics {
  NoteCardMetrics({
    required this.columnWidth,
    required this.textScaler,
    required this.textDirection,
    required this.titleStyle,
    required this.previewStyle,
    required this.labelStyle,
  });

  /// The metrics for cards of [columnWidth] as [context] would render
  /// them.
  ///
  /// Resolves the three styles the way [Text] does, accessibility bold
  /// included: a card that renders bold is a card whose height changed,
  /// and a prediction that missed it would leave the list overlapping.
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

  /// Heights already worked out, against the card that produced them.
  ///
  /// **Keyed on the card the core handed over, which compares by
  /// instance.** The generated `Card` carries three lists and compares
  /// each with `==`, which for a `List` is identity — so two cards with
  /// the same content out of two windows are two keys. That is the
  /// behaviour this wants and not a defect to work around: a refresh
  /// that re-windowed one position hands back one new instance and keeps
  /// the other few hundred, so one card is measured and the account is
  /// not. What it costs is that a card that left the view would be
  /// remembered forever, which [retain] is for.
  final Map<core.Card, double> _measured = {};

  /// The plans already worked out, keyed as [_measured] is.
  final Map<core.Card, CardPreviewPlan> _plans = {};

  /// The collages already packed, keyed as [_measured] is.
  final Map<core.Card, AttachmentBoxPlan> _collages = {};

  /// A chip's box, against the words on it.
  ///
  /// An account has a handful of label names and hundreds of notes, so
  /// the same few strings were shaped once per card on a cold measure.
  /// The names are the account's rather than any one card's, which is
  /// why the memo sits beside [_measured] rather than inside a
  /// measurement. A `String` compares by value, so this one is a real
  /// value memo.
  final Map<String, Size> _chips = {};

  /// How many distinct chip labels this instance has shaped.
  ///
  /// Read by the metrics test, because the memo above has no effect
  /// other than the one it exists for: an account of hundreds of notes
  /// and eight labels must come to eight, and a timing is not a test.
  int get chipsMeasured => _chips.length;

  /// How many cards this instance remembers, so the bound [retain]
  /// keeps is a claim rather than an assumption.
  int get cardsMeasured => _measured.length;

  /// Forgets every card that is not in [cards].
  ///
  /// Called once per recompute, before the section is packed. Without it
  /// the three memos grow by one entry per card a changed range replaced
  /// and never shrink, which on a screen that lives as long as the app
  /// does is a leak rather than a cache.
  void retain(Iterable<core.Card> cards) {
    final kept = Set<core.Card>.identity()..addAll(cards);
    _measured.removeWhere((card, _) => !kept.contains(card));
    _plans.removeWhere((card, _) => !kept.contains(card));
    _collages.removeWhere((card, _) => !kept.contains(card));
  }

  /// Whether [other] would answer everything this instance already has.
  ///
  /// What lets a recompute keep the memo. A fresh instance costs nothing
  /// to build — no measuring happens until it is asked something — so
  /// the caller builds one, asks this, and keeps whichever of the two
  /// already remembers the account.
  bool measuresLike(NoteCardMetrics other) =>
      columnWidth == other.columnWidth && stylesMatch(other);

  /// Whether [other] shapes text the way this instance does, whatever
  /// width it shapes it in.
  ///
  /// What separates a column-count toggle from a theme or a text-scale
  /// change: the first leaves every remembered height valid at the width
  /// it was taken at, and the second leaves none of them valid at any
  /// width.
  bool stylesMatch(NoteCardMetrics other) =>
      textScaler == other.textScaler &&
      textDirection == other.textDirection &&
      titleStyle == other.titleStyle &&
      previewStyle == other.previewStyle &&
      labelStyle == other.labelStyle;

  /// What is left of a column once the card's margin is off it: the
  /// card's own surface, which the collage is packed and drawn across
  /// from edge to edge.
  double get cardWidth =>
      math.max(0, columnWidth - NoteCardGeometry.margin.horizontal);

  /// What is left of the card once its padding is off it too: the width
  /// every run of text on the card is laid out across.
  double get contentWidth =>
      math.max(0, cardWidth - NoteCardGeometry.padding.horizontal);

  /// How tall the card for [card] will be.
  double heightOf(core.Card card) {
    final remembered = _measured[card];
    if (remembered != null) return remembered;
    final height = _heightOf(card);
    _measured[card] = height;
    return height;
  }

  /// Adds the rows up in the order the laid-out card does, box inside
  /// box: the text rows, the padding round them, the collage above
  /// that, and the margin last.
  ///
  /// **The order is part of the prediction.** The heights are doubles,
  /// and a sum taken in another order can land one ulp away from the
  /// laid-out card's — a disagreement the exact test catches and a
  /// person never would.
  double _heightOf(core.Card card) {
    final collage = attachmentsFor(card);
    final grid = collage.rows.isEmpty ? 0.0 : collage.height;
    final padded = NoteCardGeometry.padding.vertical + _textHeight(card);
    return NoteCardGeometry.margin.vertical + (grid + padded);
  }

  /// The rows the card's padding goes round, summed as the [Column]
  /// holding them sums its children.
  double _textHeight(core.Card card) {
    final boxes = _stripBoxes(card);
    var height =
        _titleHeight(card) + NoteCardGeometry.titleGap + planFor(card).height;
    if (boxes.isEmpty) return height;
    height += NoteCardGeometry.labelStripGap;
    return height + _stripHeight(boxes);
  }

  /// Every entry of the label strip as the box it takes, in the strip's
  /// order: the copy chip, the play icon, the labels. The copy chip is a
  /// label chip's box around other words.
  List<Size> _stripBoxes(core.Card card) {
    final copyNotice = card.copyNotice;
    final plays = attachmentsFor(card).holdsSomethingToPlay;
    return [
      if (copyNotice != null)
        _chipSize(NoteCardGeometry.copyNoticeWords(copyNotice)),
      if (plays) const Size.square(NoteCardGeometry.playIconSize),
      for (final entry in NoteCardGeometry.labelStripEntries(card.labels))
        _chipSize(entry),
    ];
  }

  /// The title row, which is the title alone: this unit draws no marker
  /// beside it, and the row is unbounded, so it grows with its words.
  double _titleHeight(core.Card card) {
    final title = card.title.isEmpty ? NoteCardGeometry.untitled : card.title;
    return _measure(title, style: titleStyle, width: contentWidth).height;
  }

  /// What the card will draw for [card]'s preview, and how tall it comes
  /// to.
  ///
  /// The card is handed this rather than working one out, which is what
  /// makes the preview one description instead of two.
  CardPreviewPlan planFor(core.Card card) {
    final remembered = _plans[card];
    if (remembered != null) return remembered;
    final plan = CardPreviewPlan.measure(
      card.preview,
      showsCheckboxes: card.showsCheckboxes,
      bounds: NoteCardGeometry.previewBounds,
      base: previewStyle,
      width: contentWidth,
      textScaler: textScaler,
      textDirection: textDirection,
    );
    _plans[card] = plan;
    return plan;
  }

  /// What space this card reserves for [card]'s pictures, and how tall
  /// that comes to.
  ///
  /// Packed at [cardWidth], because the collage is drawn flush with the
  /// card's top and sides and only the text below it keeps the padding.
  /// Bounded at [NoteCardGeometry.attachmentGridRows]: the newest six
  /// pictures, packed by the editor's own rule, so only the top row can
  /// be short and only under six pictures. That is what makes a card of
  /// six pictures, one of seven and one of sixty the same height when
  /// the pictures share a shape.
  AttachmentBoxPlan attachmentsFor(core.Card card) {
    final remembered = _collages[card];
    if (remembered != null) return remembered;
    final plan = AttachmentBoxPlan.measure(
      card.attachments,
      width: cardWidth,
      maxRows: NoteCardGeometry.attachmentGridRows,
    );
    _collages[card] = plan;
    return plan;
  }

  /// The label strip is a [Wrap], so its height is what its runs come
  /// to.
  ///
  /// **Run by run and not a count times a height.** Every chip holds one
  /// line of the same style, so a strip of chips alone is uniform — but
  /// the play icon is a 24-pixel box among them, and at a narrow width
  /// that icon can end up on a run of its own with nothing to set the
  /// run's height but itself.
  ///
  /// The arithmetic is `RenderWrap`'s own, including how it groups the
  /// gaps: a finished run contributes its height *and* the gap after it,
  /// and the last contributes only its height (`rendering/wrap.dart`).
  double _stripHeight(List<Size> boxes) {
    final width = contentWidth;
    final runs = <double>[];
    var runWidth = 0.0;
    var runHeight = 0.0;
    var placed = false;

    void place(Size box) {
      if (!placed) {
        placed = true;
        runWidth = box.width;
        runHeight = box.height;
        return;
      }
      final extended = runWidth + NoteCardGeometry.labelGap + box.width;
      if (extended > width) {
        runs.add(runHeight);
        runWidth = box.width;
        runHeight = box.height;
        return;
      }
      runWidth = extended;
      runHeight = math.max(runHeight, box.height);
    }

    boxes.forEach(place);
    if (!placed) return 0;
    var height = 0.0;
    for (final run in runs) {
      height += run + NoteCardGeometry.labelGap;
    }
    return height + runHeight;
  }

  /// One chip, never wider than the column: a chip whose name does not
  /// fit fades its label rather than pushing the strip out.
  Size _chipSize(String entry) {
    final remembered = _chips[entry];
    if (remembered != null) return remembered;
    final label = _measure(
      entry,
      style: labelStyle,
      width: double.infinity,
      maxLines: 1,
    );
    final natural = NoteCardGeometry.labelChipSize(label);
    final size = Size(math.min(natural.width, contentWidth), natural.height);
    _chips[entry] = size;
    return size;
  }

  Size _measure(
    String text, {
    required TextStyle? style,
    required double width,
    int? maxLines,
  }) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: textDirection,
      textScaler: textScaler,
      maxLines: maxLines,
    )..layout(maxWidth: width);
    final size = painter.size;
    painter.dispose();
    return size;
  }
}

TextStyle? _applyBold(TextStyle? style, bool bold) {
  if (!bold) return style;
  return style?.merge(const TextStyle(fontWeight: FontWeight.bold));
}

/// The metrics instances a list section keeps between recomputes.
///
/// **Two, because a column-count toggle is a round trip.** One instance
/// is good for one width, and it is replaced when the width moves — so
/// switching one column to two and back would measure the whole account
/// twice, at two widths it had already measured. The width the user came
/// from is the width they go back to.
///
/// A change to the text scale, the theme or the direction is not a round
/// trip: nothing remembered under the old one is valid at any width, so
/// both are dropped.
///
/// A value with no widget under it, so what it keeps can be checked
/// without a list on screen.
class NoteCardMetricsCache {
  /// One for each column count the user is toggling between.
  static const capacity = 2;

  final List<NoteCardMetrics> _kept = [];

  /// How many instances are held, so a test can read the rule rather
  /// than infer it from a timing.
  int get length => _kept.length;

  /// The instance to measure with: one already holding the answers, or
  /// [fresh] itself.
  ///
  /// [fresh] costs nothing to build — nothing is measured until it is
  /// asked something — so the caller builds one and hands it here.
  NoteCardMetrics take(NoteCardMetrics fresh) {
    for (final metrics in _kept) {
      if (metrics.measuresLike(fresh)) return metrics;
    }
    // Every kept instance shapes text the same way, or it would have
    // been cleared here already, so one of them answers for all.
    if (_kept.isNotEmpty && !_kept.first.stylesMatch(fresh)) _kept.clear();
    _kept.add(fresh);
    if (_kept.length > capacity) _kept.removeAt(0);
    return fresh;
  }
}
