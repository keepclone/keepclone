# `colour` — a note's colour, and the sheet it is picked from

What a note's stored hex paints in light and in dark, the one rung a
control — or a picture not drawn yet, or a card's play mark — takes
over it, and the palette sheet a colour is picked from.
`ADR-0033` is the decision: a note stores one `#RRGGBB`, the light
value, and each brightness renders it; Default is no colour at all.

```text
lib/notes/colour/
  note_palette.dart        the eleven swatches at Keep's values, what a
                           stored hex paints in each brightness, and
                           the control surface over a coloured note
  note_colour_sheet.dart   the sheet: Default and the eleven, the
                           current one ticked; it reports each tap and
                           stays open, unless the opener answers that
                           the colour did not take
```

## What it owns, and what it deliberately does not

It owns **what a colour looks like** and **how one is picked**. Which
notes a pick is sent to, and what is drawn on the colour, belong to
whoever opened the sheet: the list's batch bar sends it to every
selected note, the editor to the one it holds open. The app's own light
and dark are `lib/app_theme.dart`'s alone; nothing here decides them.
The sheet is drawn on the app's surface and never on the note's colour
(`ADR-0033`): its swatches are compared against a neutral ground.

## Why it is a slice of its own

Both the list and the editor paint a note's colour and open the sheet,
and the list already reaches the editor. With the palette inside
`list`, the editor could only have it through an edge back to the list
— a cycle — or as a callback every pusher of the editor would have to
remember. Here both reach it and it reaches nothing.

## The edges

None. `list` reaches both files, for the card's fill and the batch
bar's sheet; `editor` reaches both, for the screen's fill, its
controls' rung and its Colour button.
