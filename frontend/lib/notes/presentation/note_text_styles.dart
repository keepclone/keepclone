/// The numbers the editor and a card both render a note with, and the one
/// rescaling between them.
///
/// A note is drawn in two sizes. The editor draws body text at `bodyLarge`
/// and a card draws it at `bodyMedium`, and "the card renders what the
/// editor renders" means the same *relations* at the card's own size: a
/// heading stands the same amount above body text, and a checkbox takes the
/// same share of a line. Every number here is stated at
/// [noteBodyReferenceSize] and [noteScaledToBody] answers it at any other.
///
/// **Constants, not a function of a theme.** The editor's own members are
/// `static const` and are built from each other — `NoteLineGutter.indentStep`
/// is `NoteCheckbox.width + NoteCheckbox.gap` — so a table that could only
/// answer at runtime would turn a chain of compile-time constants into
/// method calls all the way down the gutter, for numbers that do not depend
/// on a theme at all.
library;

import 'package:flutter/material.dart';

/// What the editor draws body text at, and the size every number below is
/// stated at.
const noteBodyReferenceSize = 16.0;

/// AppFlowy's own heading sizes, indexed by level.
///
/// Index 0 is unreachable — a heading node's level starts at one — and is
/// kept so the list can be indexed by level directly.
const noteHeadingSizes = [32.0, 28.0, 24.0, 18.0, 18.0, 18.0];

/// The column a checkbox stands in, which is also one level of nesting.
const noteCheckboxColumn = 26.0;

/// What separates that column from the words beside it.
const noteCheckboxGap = 4.0;

/// The box itself, which is smaller than the column it stands in.
const noteCheckboxGlyph = 20.0;

/// [atReference] at a body size of [bodyFontSize].
double noteScaledToBody(double atReference, double bodyFontSize) =>
    atReference * bodyFontSize / noteBodyReferenceSize;

/// What a heading of [level] is sized at, at [noteBodyReferenceSize].
///
/// A level the table does not carry falls back to its last entry, which is
/// what AppFlowy's own builder does with one.
double noteHeadingSize(int level) =>
    level >= 0 && level < noteHeadingSizes.length
    ? noteHeadingSizes[level]
    : noteHeadingSizes.last;

/// What a heading of [level] is sized and weighted at, beside body text of
/// [bodyFontSize].
///
/// Only the size and the weight: everything else — the family, the colour,
/// the line height — belongs to whatever this is merged over, which is the
/// editor's own text style in one place and a card's `bodyMedium` in the
/// other.
TextStyle noteHeadingStyleFor(int level, {required double bodyFontSize}) =>
    TextStyle(
      fontSize: noteScaledToBody(noteHeadingSize(level), bodyFontSize),
      fontWeight: FontWeight.bold,
    );
