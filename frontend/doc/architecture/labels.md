# Labels, and the order they are shown in

How the label set is stored locally, why a name is compared the way it is,
and why every comparison goes through one index. The wire format — one record
holding the whole set, merged by union — is
[`doc/architecture/account-records.md`](../../../doc/architecture/account-records.md).

`labels` exists because a label can outlive its notes: Keep lets you create
an empty one, rename it and delete it, none of which a list derived from
notes can express. **Rows are never deleted from it.** A label leaves through
its state, because the labels record merges by union on arrival and any
device holding an older copy would otherwise resurrect it.

Notes reference labels **by id**, through `note_labels`, so renaming one is a
single small write rather than a rewrite of every note carrying it. The array
a snapshot carries is a wire format and stops there: locally the relation is
a relation, which is what makes "every note carrying this label" an indexed
query rather than a pass over every note decoding JSON. SQLite can query a
JSON array — `json_each` is a table-valued function — but it cannot index
one, so the column version was a scan with no way out of it.

A note's labels are a **set**: nothing stores an order, because label order
is a display rule rather than data. `LabelIndex` applies it — every list of
labels it hands out is already sorted by name, so the drawer, the labels
page, a note's card and the editor all say nothing about ordering and cannot
disagree about it.

**How many of them get shown is the card's rule and not the index's.**
`NoteCard` renders at most three entries — beyond that, two labels and a
chip reading `and N more`. The count is a chip like the rest because no chip
on a card is a control, so it promises nothing the labels beside it do. That
budget is a layout constraint of one tile, so it lives in `_LabelStrip`
beside the card; in `LabelIndex` it would apply to the drawer and the
pickers too, which show every label there is.

That sort goes through `core/util/name_order.dart`, which folds case **and
accents** before comparing. Dart's `compareTo` works on UTF-16 code units, so
every accented letter lands after `z` — "Ärzte" past "Zoo", which is wrong in
German and obvious on screen. Folding gives DIN 5007-1 order (ä as a, ß as
ss). It is not locale-aware: Swedish sorts ä after z deliberately, and this
gets that wrong. Proper collation needs ICU, which Dart's `intl` does not
ship.

**The same fold decides whether two names are the same name**, through
`namesMatch` beside the comparator. Ordering and equality that disagree are
worse than either being wrong: matching on `toLowerCase()` while sorting on
the fold left "Strasse" and "Straße" side by side in the list and counted as
two labels, so typing one minted a second id. `namesMatch` is what
`LabelIndex.findByName` answers with — the lookup that decides whether a
typed name reuses an existing label — and what `LabelService` groups by when
it collapses duplicates arriving from another device. It is not
`compareNames(a, b) == 0`, which breaks a fold tie with the originals so the
order stays total and therefore separates exactly that pair.

That collapse is also the migration: an account already holding both
spellings, created when equality was case-only, aliases one into the other
on the next labels record it applies, because the pass reads the whole label
set rather than the entries the record brought.

What a snapshot encodes is sorted by id, so a note whose labels
did not change encodes identically every time and no history diff shows an
edit nobody made. An id always resolves —
through an alias for merged labels, to a marker for purged ones — so every
label comparison goes through `LabelIndex`, an immutable snapshot of the
label set with synchronous `resolve()`. Skipping it does not crash; it
silently mismatches, which is worse.

That is why label filtering is **not** in `NoteRepository`: deciding whether
a note's raw ids mean the label being filtered on needs the label set, so
`NotesListCubit` watches both and joins them. The index reaches the UI
anyway, because rendering a note's chips needs it too.

## `String.compareTo` sorts by UTF-16 code unit, so "Ärzte" comes after "Zoo"

```yaml
trap:
  binds:
    - frontend/lib/core/util/name_order.dart
    - frontend/lib/notes/domain/**
```

Anywhere a list of user-typed text is shown alphabetically, sort through
`core/util/name_order.dart` rather than directly. The label lists compare in
Dart, through `compareNames`. `NoteSortOrder.title` cannot: it orders in SQL,
where a comparator cannot reach, and SQLite's `BINARY` collation has the same
fault plus a case one. So it stores the fold instead — `notes.title_folded`,
written by `foldName` at every path that writes a title
([`persistence.md`](persistence.md)). One rule, reached two ways; changing it
means backfilling that column.

## An `IconButton` renders its icon 12 pixels in from where a bare `Icon` would

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/labels/**
```

`padding: EdgeInsets.zero` with tight `constraints` does not bring it back.
`MaterialTapTargetSize.padded` — the default everywhere but desktop —
inflates the button's *layout* box to 48 square, not only its hit area, so
the icon stays centred in 48 however tight the constraints are. Aligning the
two takes three settings for the one property: zero padding, a `minimumSize`
of the icon's own width, and `tapTargetSize: MaterialTapTargetSize.shrinkWrap`.
It matters wherever a row swaps a quiet `Icon` for a button when it wakes —
the labels page's create row does — because the shift moves the `ListTile`
title with it, and the user reads that as the field jumping (`F051`).
