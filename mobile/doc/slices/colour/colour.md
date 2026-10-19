# `colour` — a note's colour, and the sheet it is picked from

What the core's answer for a note's colour paints in the brightness the
app draws in, the palette the theme carries, and the sheet a colour is
picked from. `ADR-0033` is the decision: a note stores one `#RRGGBB`,
the light value; the core reads it and hands every card and note a
`NoteColour` with its fills in both brightnesses; Default is no colour
at all.

```text
lib/notes/colour/
  note_palette.dart        the fill and the control's fill a NoteColour
                           paints in one brightness, a Flutter colour
                           from the core's 0xRRGGBB, and
                           NotePaletteTheme, the core's palette carried
                           on each ThemeData
  note_colour_sheet.dart   the sheet: Default and the core's eleven, the
                           current one ticked; it reports each tap's
                           stored value and stays open, unless the
                           opener answers that the colour did not take
```

## What it owns, and what it deliberately does not

It owns **how a colour is painted** and **how one is picked**. It
decides no colour: the swatches, the shade an imported hex moves to and
the control step are the core's (`core/crates/keepclone-core/src/
colour.rs`), and so are the app's own light and dark, which
`lib/app_theme.dart` builds from `theme()`. Nothing here parses a hex or
compares one. Which notes a pick is sent to, and what is drawn on the
colour, belong to whoever opened the sheet: the list's batch bar sends
it to every selected note, the editor to the one it holds open. The
sheet is drawn on the app's surface and never on the note's colour
(`ADR-0033`): its swatches are compared against a neutral ground.

The sheet ticks Default for no colour, a swatch for the swatch the core
matched (in any case), and no tile for an imported or unreadable colour,
even one that paints like a swatch.

## Why it is a slice of its own

Both the list and the editor paint a note's colour and open the sheet,
and the list already reaches the editor. With the palette inside
`list`, the editor could only have it through an edge back to the list
— a cycle — or as a callback every pusher of the editor would have to
remember. Here both reach it.

## The edges

One: `core`, for the generated types it paints (`NoteColour`, `Fill`,
`Swatch`). `list` reaches both files, for the card's fill and the batch
bar's sheet; `editor` reaches both, for the screen's fill, its controls'
rung and its Colour button; `app` reaches `note_palette.dart`, to put the
palette on the two themes it builds.
