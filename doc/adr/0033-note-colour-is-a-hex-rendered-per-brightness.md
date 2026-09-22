---
id: ADR-0033
kind: decision
title: A note's colour is a hex on the record, rendered per brightness
area: system
status: accepted
built: full
decided: 2026-08-19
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
    evidence: ../../frontend/lib/core/theme/note_palette.dart
  - id: r4
    kind: empirical
    claim: >-
      Any other hex is derived rather than rejected: its own hue and
      saturation at a lightness of 0.20, which is the largest value at which
      `onSurface` clears 4.5:1 over every hue in the dark scheme. It reaches
      4.69:1 at 0.20 and 4.49:1 at 0.205, and the worst hue is 60 -- pure
      yellow, which is what an importer is most likely to send.
    evidence: ../../frontend/test/core/control_chrome_contrast_test.dart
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
refines: [ADR-0018]
depends_on: [ADR-0026]
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0033
binds:
  - frontend/lib/core/theme/note_palette.dart
  - frontend/lib/notes/**
  - frontend/doc/architecture/notes-list.md
  - frontend/doc/architecture/editor-screen.md
  - frontend/doc/architecture/trash.md
  - doc/architecture/records.md
detail:
  - frontend/doc/architecture/editor-screen.md
  - frontend/doc/architecture/notes-list.md
  - frontend/doc/architecture/trash.md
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
app ships carry both values, one record per swatch, in
`core/theme/note_palette.dart`. One record and not two lists: eleven lights
in one list and eleven darks in another is a table that dies of a reorder
nobody notices, and the symptom is a swatch rendering another swatch's dark.

A hex *outside* the eleven is derived instead: its own hue and saturation, at
a fixed lightness. The derivation does not have to reproduce Keep — the table
is what does that — it has to be readable, and 0.20 is where that stops being
a matter of taste. `onSurface` over a fully saturated colour in the dark
scheme reaches 4.69:1 at lightness 0.20 and 4.49:1 at 0.205, and the worst
hue is 60: pure yellow, which is exactly what an importer is most likely to
send. Keep's own eleven darks sit between 0.15 and 0.32, so 0.20 is inside
the band they occupy rather than beside it. Setting the lightness rather than
scaling it is what makes a source that is *already* dark land in the same
band as a pastel one.

The resolution is four steps, and the order is the whole rule:

| The stored value | What it paints |
|---|---|
| absent | nothing — Default |
| one of the eleven, in any case | its light or its dark, from the table |
| any other `#RRGGBB` | itself in light, derived in dark |
| anything else | nothing |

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

On a card the colour is the surface and never a row, so it is not a term in
the height prediction
([ADR-0031](0031-a-card-from-the-core-a-layout-per-shell.md)). A coloured card
and an uncoloured one holding the same thing measure the same.

## Cost accepted

- **The table is Keep's, and this app's scheme is not.** Nothing guarantees
  the two agree, so every swatch is held to 4.5:1 against `onSurface` in
  both brightnesses by a test rather than by inspection. A swatch that
  stopped clearing it would have to be replaced.
- **A derived dark is not Keep's dark.** An importer writing a colour
  outside the eleven gets a sensible rendering rather than the one its
  source would have drawn. Adding it to the table is what makes it exact,
  and that is a deliberate edit rather than something that happens by
  itself.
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
