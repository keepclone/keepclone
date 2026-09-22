/// The numbers a card renders a note's own text with, and the one
/// rescaling between them.
///
/// A note is drawn in two sizes. The editor draws body text at
/// `bodyLarge` and a card draws it at `bodyMedium`, and "the card
/// renders what the editor renders" means the same *relations* at the
/// card's own size: a heading stands the same amount above body text,
/// and a checkbox takes the same share of a line. Every number here is
/// stated at [cardBodyReferenceSize] and [cardScaledToBody] answers it
/// at any other.
///
/// **Constants, not a function of a theme.** None of them depends on a
/// theme at all, and a table that could only answer at runtime would
/// turn a chain of compile-time constants into method calls.
library;

import 'package:flutter/material.dart';

import '../../../core/core_bindings.dart';

/// What the editor draws body text at, and the size every number below
/// is stated at.
const cardBodyReferenceSize = 16.0;

/// The heading sizes, by the level the core names.
///
/// The core answers [Heading.one] and [Heading.two] and nothing deeper,
/// which is the whole of the toolbar's own offer.
const cardHeadingOneSize = 32.0;
const cardHeadingTwoSize = 28.0;

/// The column a checkbox stands in, which is also one level of nesting.
///
/// Google Keep's own, read off a Galaxy S23 frame where 3px is exactly
/// 1dp: its box occupies 58 to 82 out from the screen edge — Material's
/// 24dp icon box, no wider.
const cardCheckboxColumn = 24.0;

/// What separates that column from the words beside it.
///
/// Keep's box ends at 82 and its words begin at about 94.
const cardCheckboxGap = 12.0;

/// The box itself, which fills the column it stands in.
///
/// The ink is an 18dp square, which is what a 24dp `check_box` icon
/// draws inside its own box — so the column, the glyph and the painted
/// square are Keep's three figures and not three choices.
const cardCheckboxGlyph = 24.0;

/// [atReference] at a body size of [bodyFontSize].
double cardScaledToBody(double atReference, double bodyFontSize) =>
    atReference * bodyFontSize / cardBodyReferenceSize;

/// What a [heading] is sized at, at [cardBodyReferenceSize], or null
/// where the line is body text.
double? cardHeadingSize(Heading heading) => switch (heading) {
  Heading.none => null,
  Heading.one => cardHeadingOneSize,
  Heading.two => cardHeadingTwoSize,
};

/// What [heading] is sized and weighted at, beside body text of
/// [bodyFontSize], or null where the line is body text.
///
/// Only the size and the weight: everything else — the family, the
/// colour, the line height — belongs to whatever this is merged over,
/// which is the card's own `bodyMedium`.
TextStyle? cardHeadingStyleFor(
  Heading heading, {
  required double bodyFontSize,
}) {
  final size = cardHeadingSize(heading);
  if (size == null) return null;
  return TextStyle(
    fontSize: cardScaledToBody(size, bodyFontSize),
    fontWeight: FontWeight.bold,
  );
}

/// What a row saying how many of a note's items are ticked reads.
///
/// Singular for one, which is what Google Keep says too.
String checkedItemsLabel(int count) =>
    count == 1 ? '1 checked item' : '$count checked items';
