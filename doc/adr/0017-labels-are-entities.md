# ADR-0017: Labels are entities locally; label sync is deferred

- **Status:** **Superseded by [ADR-0018](0018-records-on-the-wire.md)**
- **Decided:** 2026-08-01 · **Superseded:** 2026-08-01
- **Detail:** [`frontend/doc/architecture.md`](../../frontend/doc/architecture.md)

> Superseded within the day. The local model here was right and survives;
> the deferred sync question it left open is answered by
> [ADR-0018](0018-records-on-the-wire.md), which also changes label
> references from names to ids. Kept for the reasoning about why labels
> needed to be entities at all.

A label is a row in a local `labels` table, not merely a string found inside
notes. A note still stores its own labels in `notes.labelsJson`, and that is
still what crosses the wire, inside the note's snapshot.

**Labels have no representation of their own on the wire.** A label that no
note carries stays on the device that made it.

## Why they became entities

Keep lets you create a label before anything carries it, rename one, and
delete one. None of those are expressible over a list derived from notes:
there is nowhere for an empty label to live, and rename and delete need a
canonical name to act on rather than a name inferred from usage.

Identity is the **name**, not a generated id, which is also how Keep behaves
— renaming a label rewrites every note carrying it rather than notes
pointing at a stable id. That keeps `notes.labelsJson` a plain array of
strings, so [ADR-0011](0011-one-snapshot-per-note.md)'s snapshot format is
untouched.

## Why sync is deferred rather than decided in passing

Labels are **account**-scoped and the wire model is **note**-scoped
([ADR-0011](0011-one-snapshot-per-note.md)). Giving them a home means one of:

- a reserved note id acting as an account-settings record — the server is
  blind, so it would not notice, but it overloads "note" to mean two things;
- a second synced entity kind, which reintroduces the discriminator
  ADR-0011 removed;
- leaving them derived, which is what this ADR exists to escape.

Each is a real decision with consequences, and none was needed to ship the
labels UI. Inventing a wire format as a side effect of building a drawer is
exactly what the ADR process is meant to prevent.

## What the gap actually costs

Less than it sounds. Labels **in use** travel inside the notes carrying
them, and `SyncRepository.applyRemote` registers them on arrival, so a
device learns a label as soon as one of its notes lands. The list heals
itself; only an empty label is device-local.

The visible symptom: create a label on the phone, touch no note with it, and
it will not appear on the laptop.

## Cost accepted

- Renaming or deleting a label rewrites every note carrying it, and queues a
  snapshot per touched note. At personal-notes scale that is fine; at
  thousands of notes on one label it is a burst of sync traffic.
- Two devices renaming the same label differently converge per note under
  last-write-wins rather than per label, so a note can end up with the loser's
  name until it is next edited.

## To change

Pick one of the three options above and write it up. The local model here
does not constrain that choice: whatever the wire format, this table stays
the client's view of it.

## Revisions

- **2026-08-01** — Created alongside the drawer and labels UI.

- **2026-08-01** — Superseded by [ADR-0018](0018-records-on-the-wire.md).
  The open question — where an account-scoped entity lives on a note-scoped
  wire — was answered by generalising the wire from notes to records, rather
  than by any of the three options listed above. Labels are now referenced
  by id, so the "renaming rewrites every note" cost recorded here is gone.
