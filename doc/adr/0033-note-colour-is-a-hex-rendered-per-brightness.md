---
id: ADR-0033
kind: decision
title: A note's colour is a hex on the record, rendered per brightness
area: system
status: accepted
built: full
decided: 2026-08-19
revised: [2026-10-18, 2026-10-19]
rationale:
  - id: r1
    kind: logical
    claim: >-
      A note stores one hex and never a name from a closed set. A name is a
      vocabulary two clients have to agree on before a note can carry a
      colour at all; a hex is a value any importer can translate into
      without asking anybody.
  - id: r2
    kind: logical
    claim: >-
      The stored value is always the light one, whatever brightness the
      palette was open in. It is the colour's identity rather than its
      rendering, so one record reads as Keep's light coral on one device and
      Keep's dark coral on another.
  - id: r3
    kind: empirical
    claim: >-
      Keep's dark values are not derivable from its light ones -- Sand goes
      from a yellow at hue 54 to a brown at hue 35 -- so the colours this app
      ships render from a light/dark pair table rather than from a formula.
      One record per swatch carrying both, because two parallel lists is the
      drift a table like this dies of.
    evidence: ../../core/crates/keepclone-core/src/colour.rs
  - id: r4
    kind: preference
    claim: >-
      Any other hex is derived rather than rejected, by one rule in both
      brightnesses: it keeps its own hue and saturation, and its lightness
      moves only as far as `onSurface` on a control over it needs to clear
      4.5:1 -- from the colour as sent in light, from 0.20 in dark. The
      note keeps the one ink and the fill moves, so a colour that already
      reads in light paints exactly as sent.
    owner: user
  - id: r5
    kind: logical
    claim: >-
      A value that is not `#RRGGBB` renders uncoloured, throws nothing and
      quarantines nothing, and is stored and re-emitted verbatim. Colour is
      decoration: holding the record over one would cost the user their
      text, and normalising it on the way in would strip it for every device
      that does understand it.
  - id: r6
    kind: preference
    claim: >-
      The palette this app offers is Keep's eleven plus Default, at Keep's
      own light values, so an imported Keep note lands exactly on a swatch
      the sheet shows as selected.
    owner: user
  - id: r7
    kind: preference
    claim: >-
      The colour reaches the whole editor screen -- body, app bar and bottom
      strip -- the way Keep does, rather than a coloured panel between two
      grey bars.
    owner: user
  - id: r8
    kind: logical
    claim: >-
      The field is additive, round-trippable and coupled to no other field,
      so it is exactly the case ADR-0026 §3 covers and the payload
      generation is not bumped for it.
  - id: r9
    kind: empirical
    claim: >-
      A control on the note, not its text, is what bounds the move: its fill
      is the note's stepped 0.07 toward `onSurface`, so it sits closer to the
      ink than the note does. At a fixed hue and saturation readability only
      grows as lightness moves away from the ink, so the move always ends.
      Against the app's two schemes, at 0.20 in dark every hue reads but the
      yellows of about 55 to 75 degrees, which move down by at most 0.015;
      in light, pure blue as sent reads at 2.00:1 for text and 1.84:1 on a
      control, and rises to a lightness of about 0.74.
    evidence: ../../core/crates/keepclone-core/src/colour.rs
  - id: r10
    kind: preference
    claim: >-
      A ticked checklist row keeps the same 0.65 dim on every note, as Keep
      greys a ticked item, although on a coloured note its words fall
      below 4.5:1 -- 3.16:1 on Fog in dark, 3.91:1 on Peach in light. It is
      de-emphasised on purpose; the strike and the checked section still
      say it is done.
    owner: user
alternatives:
  - name: A name from a closed set, translated by each importer
    rejected_because: >-
      It makes a shared vocabulary a precondition for a note having a colour
      at all, in both directions: this app would have to agree its names
      with every source before an import could carry one.
  - name: A NoteColour value type parsed at the data boundary
    rejected_because: >-
      It turns an unreadable value into a parse failure to handle in three
      places, and it still has to keep the original string beside the parsed
      one in order to re-emit it verbatim -- which is the raw string, plus
      ceremony.
  - name: Colour as a fourth parameter on NoteRepository.update
    rejected_because: >-
      Default is a real choice, so one nullable parameter would have to mean
      both "leave it alone" and "clear it" -- the reason trash state is
      already kept out of that method.
  - name: A scoped Theme over the editor carrying the note's colour
    rejected_because: >-
      It would recolour the two bars without touching them, and also every
      dialog, sheet, snackbar and pushed route the editor opens -- including
      the palette, whose swatches would then sit on the colour they are
      offering.
  - name: Bumping the payload generation
    rejected_because: >-
      Additive, round-trippable and coupled to nothing: ADR-0026 §3 is
      exactly this case, and §5 says bump rarely.
  - name: Any other hex as sent in light, at a fixed lightness of 0.20 in dark
    rejected_because: >-
      Light has no bound at all: pure blue puts the text at 2.00:1 and a
      control at 1.84:1. And 0.20 was sized for text on the fill, so on
      strong yellows a control's icon misses 4.5:1 in dark, down to 4.12:1.
  - name: One light floor, lifting every imported colour to a lightness of 0.745
    rejected_because: >-
      It changes colours that read as sent -- yellow clears 13.9:1 on a
      control -- to reach the few that do not.
  - name: One fixed light lightness of 0.80 for every imported colour
    rejected_because: >-
      It changes every colour, pale ones darker, and at full saturation is
      still brighter than Keep's eleven, which are muted as well, so the
      grid does not match Keep either.
  - name: Text and icons that turn white where the dark ink fails
    rejected_because: >-
      About one colour in ten reads with neither ink (#FF0000: 3.83:1 dark,
      3.94:1 white), so it needs a lift as well; every role on the note
      needs a second ink; and it holds in light only, since dark never shows
      the colour as sent.
  - name: Recording the cost and leaving the colour as it is
    rejected_because: >-
      It ships a known readability miss on purpose.
  - name: A fixed dark lightness of 0.18 for every imported colour
    rejected_because: >-
      It looks the same as moving only the yellows, and beside the light
      rule, which has to be a search, a constant is a second mechanism.
  - name: A ticked row undimmed on a coloured note
    rejected_because: >-
      It reads everywhere, but loses Keep's grey on every coloured note, so
      a ticked item there looks like an unticked one with a line through it.
  - name: A dim per fill, the faintest that still clears 4.5:1
    rejected_because: >-
      The grey changes from colour to colour and is nearly gone on dark
      Fog, at the cost of a search per fill and a test over every one; the
      grey as it is reads well enough.
  - name: No control step over an imported colour in dark
    rejected_because: >-
      The buttons would sit flat on the note, losing the one rung a coloured
      note has.
refines: [ADR-0018]
depends_on: [ADR-0026]
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0033
binds:
  - core/crates/keepclone-core/src/colour.rs
  - mobile/lib/notes/**
  - mobile/doc/architecture/notes-list.md
  - mobile/doc/architecture/editor.md
  - doc/architecture/records.md
detail:
  - mobile/doc/architecture/editor.md
  - mobile/doc/architecture/notes-list.md
---

# ADR-0033: A note's colour is a hex on the record, rendered per brightness

Every Keep note carries a colour, and it is the field most visible to a user
comparing before and after a migration. The question this settles is not
whether a note has one — it is what a note *stores*, given that a stored
colour is one value and this app has two brightnesses.

## The record stores a hex, and it is the light value

A note's `colour` is `#RRGGBB` or nothing. Nothing means Default, which is a
real choice a user makes and not an absence of information.

**A hex rather than a name from a closed set**, because a name is a
vocabulary. With names, an importer cannot write a colour until this app and
the source agree on what to call each one, and this app cannot add a colour
without every other reader learning the word. With a hex, an importer
translates whatever palette it came from into a value, and Keep's own twelve
become twelve hex values like any others. It is also what makes the import
decision separable: what a lossless Keep import means is `U004`'s question,
and it now translates *into* this field instead of negotiating it first.

**Always the light value**, whatever brightness the palette was open in. The
stored hex is the colour's identity, not its rendering: a note coloured on a
phone in dark mode is the same coral as one coloured on a laptop in light
mode, and each device paints its own brightness from the one value. A
brightness-dependent store would make the same note two different records
depending on where it was last touched.

## The eleven render from a table, and everything else is derived

Keep's dark values are not a function of its light ones. Sand is `#FFF8B8`,
a yellow at hue 54; its dark is `#7C4A03`, a brown at hue 35. Keep shifts
hue as well as lightness, and no formula recovers that — so the colours this
app ships carry both values, one record per swatch, in the core's
`core/crates/keepclone-core/src/colour.rs`. One record and not two lists:
eleven lights in one list and eleven darks in another is a table that dies of
a reorder nobody notices, and the symptom is a swatch rendering another
swatch's dark.

A hex *outside* the eleven is derived instead, by one rule in both
brightnesses: it keeps its own hue and saturation, and its lightness moves
only as far as the note's text and buttons need to read. The derivation does
not have to reproduce Keep — the table is what does that — it has to be
readable. That rule is a maintainer call, made from renderings of the
options, so a later agent escalates it rather than re-deriving it.

**A control is the bound, not the text.** A pill or circle on the note wears
the note's colour stepped 0.07 toward `onSurface`, so it always sits closer
to the ink than the note does; a lightness sized for the text alone holds
the text and leaves the buttons short. The rule is therefore that
`onSurface` clears 4.5:1 on the control, and the text clears it with room.

**Where it starts.** In light, the colour as sent: one that already reads —
strong yellow, orange, sky, a pastel — paints exactly as sent, and a dark or
strong one is lifted to the nearest shade of itself that reads. Pure blue
rises from 2.00:1 for its text and 1.84:1 on a control to a lightness of
about 0.74. In dark, 0.20: Keep's own eleven darks sit between 0.15 and 0.32,
so it is inside the band they occupy, and setting the lightness rather than
scaling it is what makes a source that is *already* dark land in the same
band as a pastel one. Every hue reads at 0.20 but the yellows of about 55 to
75 degrees, which move down by at most 0.015, too little to see.

**It always ends.** At a fixed hue and saturation readability only grows as
the lightness moves away from the ink — up in light, down in dark — and at
1 or 0 every colour reads. The search checks the colour as it will be
painted, eight bits a channel, so what it returns reads by construction.
The tests in `colour.rs` hold both pairs at every hue, saturated and half
saturated, from dark sources to pale, in both brightnesses, and that a
moved colour stops within 0.01 of where it starts to read.

What moves is only what a device paints. The record keeps the hex that was
sent, and it is still the light value: for the eleven that is also what light
paints, and for any other colour it is the colour the rule starts from.

The resolution is four steps, and the order is the whole rule:

| The stored value | What it paints |
|---|---|
| absent | nothing — Default |
| one of the eleven, in any case | its light or its dark, from the table |
| any other `#RRGGBB` | its own hue and saturation, at the lightness nearest its start at which it reads: itself in light when it already does, 0.20 in dark unless it is a yellow |
| anything else | nothing |

## The core reads it, and a shell paints what it is handed

The rule above is the same on every platform, so it is the core's
([P001](../principles/P001-one-core-and-a-shell-per-platform.md) r3), and
so are the fixed theme colours it measures against. The core reads the
stored text once per card and per note and hands a shell what it paints:
`NoteColour`, a swatch by its place in the palette, a shade, or
unreadable, each painted one carrying its fill and its control's fill in
both brightnesses. `None` is Default. A shell picks the brightness it is
drawing and parses no hex; which brightness shows is the platform's
input, and a flip must not wait on the core. The palette the sheet offers,
with each swatch's name and stored value, comes from the same place.

`NoteColour` is what a read answers, not what is stored, which is why the
alternative of a parsed value at the data boundary stays rejected: the
record keeps the raw string, and the core reads it afresh each time.

## An unreadable value costs the note its colour and nothing else

A reader that meets something other than `#RRGGBB` shows the note
uncoloured. It does not throw, and it does not quarantine
([ADR-0024](0024-unapplicable-records-are-quarantined.md)): colour is
decoration, and holding a record over its decoration would cost the user
their text. The value is stored and re-emitted exactly as it arrived, so a
device that *does* understand it keeps it — which is what stops a mixed
fleet from quietly stripping colours the oldest client cannot read.

That falls out of storing the raw string rather than a parsed value: nothing
normalises it on the way in, so nothing can lose it on the way out. `colour`
is a *declared* payload field, so ADR-0026 §3's carry-through of unknown
fields does not cover it — the column is what carries it, and the declaration
is what stops the gateway carrying it twice.

Translating a foreign palette into hex is the importer's problem, and failing
to is the importer's error to report. It is not this decision's to design
around.

## The palette, and how far the colour reaches

Two maintainer calls, recorded as such so that a later agent escalates them
rather than re-deriving them:

- **The palette is Keep's eleven plus Default**, at Keep's own light values.
  An imported Keep note therefore lands exactly on a swatch the sheet shows
  as selected, rather than near one.
- **The colour reaches the whole editor screen** — body, app bar and bottom
  strip — the way Keep does, rather than a coloured panel between two grey
  bars.

The second has a consequence worth stating, and `B025` is where it settled.
There is room over a coloured note for exactly **one** rung: `onSurface` over
a 0.07 blend is 4.545:1 on Fog in dark and 0.08 drops it under 4.5, while
halving the blend to 0.035 leaves Peach's step below the luminance gap this
project already calls invisible. Three visible surfaces — the note, a bar
over it, a control on that bar — cannot all be read on this palette.

So the rung is the **control's**, and both bars paint nothing at all on a
coloured note. What shows through them is whatever the screen behind is
painting, which is the note today and a background image later — Keep's bars
show an image through rather than covering it, and a bar spending an opaque
step could not. `F048`'s and `F056`'s scrolled-under band is unchanged on a
note with no colour, which is the only place there is a surface for it to
step off.

One more maintainer call, from renderings of the options (`RFC027`):
**a ticked row keeps its dim on a coloured note.** Its words and box draw
at 0.65 on every note, Keep's grey, and that is the one piece of a
note's content below 4.5:1. The fill is not moved for it: the fill is sized for
`onSurface`, and no dim that stays visible clears 4.5:1 on Fog in dark.

On a card the colour is the surface and never a row, so it is not a term in
the height prediction
([ADR-0031](0031-a-card-from-the-core-a-layout-per-shell.md)). A coloured card
and an uncoloured one holding the same thing measure the same.

## Cost accepted

- **The table is Keep's, and this app's scheme is not.** Nothing guarantees
  the two agree, so every swatch is held to 4.5:1 against `onSurface` in
  both brightnesses by a test rather than by inspection. A swatch that
  stopped clearing it would have to be replaced.
- **A colour outside the eleven is not always the one sent.** An importer
  writing one gets a readable shade of it rather than the one its source
  would have drawn: a dark or strong colour is lifted in light, and every
  colour takes a dark shade of itself in dark. Adding it to the table is
  what makes it exact, and that is a deliberate edit rather than something
  that happens by itself.
- **A ticked row reads below 4.5:1 on some colours**: 3.16:1 on Fog in
  dark, 3.91:1 on Peach in light, 4.43:1 on Peach in dark. It is the
  deliberate exception to the project's text rule (r10).
- **Background images are not colours.** Keep has them; the export does not
  carry them as attachments, and nothing here is a step toward them.

## To change

Adding a swatch is an entry in the table plus its two values, and the
contrast test is what says whether it may ship. Changing what is *stored* —
to a name, to a pair, to a brightness-dependent value — is a payload change
and would need a generation bump under
[ADR-0026](0026-payload-format-versioning.md), because every existing note's
colour would have to be reinterpreted.

## Relations

It refines [ADR-0018](0018-records-on-the-wire.md) by adding one field to the
note payload it defines, and depends on
[ADR-0026](0026-payload-format-versioning.md) for the rule that lets it be
added without a generation bump: reverse that, and this field would have
needed one.

## Revisions

- **2026-10-18** — What a colour outside the eleven paints (r4, now a
  preference; r9 added). The light value was painted as sent, with no
  bound, so a dark or strong colour was unreadable: pure blue put the text
  at 2.00:1. The dark lightness of 0.20 was sized for the text, so a
  control's icon missed 4.5:1 on strong yellows, down to 4.12:1. One rule
  answers both: the maintainer chose it on 2026-10-06 from renderings of
  the options now under `alternatives`, and r9 is the measurement it rests
  on. The path of the table is corrected to the shell's.
- **2026-10-18** — A ticked row keeps its 0.65 dim on a coloured note (r10
  added), below 4.5:1 on some colours. The maintainer chose it in `RFC027`
  from renderings of the three options; the other two are now under
  `alternatives`.
- **2026-10-19** — Where the colour is read: in the core, which holds the
  table, the rule, the control step and the theme colours, and hands a
  shell the fills to paint (RFC025, answered e; P001 r3 revised the same
  day). The evidence paths of r3 and r9 and the table's path move with
  it. No preference claim changes, and nothing painted changes but the
  rim of a round control, whose anti-aliased edge now blends from the
  8-bit control instead of the unrounded one, by one level of 255.
