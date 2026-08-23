# Reviewing a copy nobody asked for

Two devices edit one note without seeing each other's version, and the client
keeps both sides rather than losing one
([ADR-0027](../../../doc/adr/0027-fork-detection-and-resolution.md)). That
much happens without the user: the pulled version stays the note, the local
edit becomes a **copy**, and a `SnackBar` says so. This page is the surface
that comes after — comparing the two and collapsing back to one. Where the
copies are made is [`outbox-gate.md`](outbox-gate.md).

## A copy says what it is on the record

Two fields, on the note and in its payload, and their lifetimes are why they
are two:

```yaml
forked_from: "{record_id, change_id} — where the copy came from. Permanent,
              and it is what a history view will walk (F028)."
copy_cause:  "edited_in_two_places | deleted_elsewhere — that the copy is
              still waiting to be looked at. Cleared by 'keep both'."
```

`copy_cause` names two situations that are **not** the same thing, and until
it existed the app called both of them conflicts:

| cause | what happened | is there a second side? |
|---|---|---|
| `edited_in_two_places` | the outbox gate found a stale-based row, or a version landed under a live editor ([ADR-0030](../../../doc/adr/0030-versions-arriving-under-a-live-editor.md)) | yes — an ordinary note |
| `deleted_elsewhere` | a device the server signed out came back with an edit for a note the account had deleted | no, by construction: that record is purged |

**Nothing rewrites the title.** The copy path used to prefix it with
`Conflicted copy: `, which was the only marking there was — and it edited
words the user typed and never asked to have edited. A cause on the record
carries the same fact, tells the two situations apart, and reaches every
device rather than only the one that made the copy.

The value is the wire's own spelling, in the column as well as in the
payload, so renaming a Dart enum member cannot silently re-read stored rows
as a different cause. A cause this build does not know reads as absent: it is
a marking rather than content, and holding a note back over one would cost
the user their text to say nothing they could not already see.

## What deleting the original costs the copy

`forked_from` is not only provenance. A copy's own history starts at the
fork, and everything before it lives once, under the record the copy came
from ([ADR-0027](../../../doc/adr/0027-fork-detection-and-resolution.md) §4).
Purging that record destroys those versions, and they exist nowhere else:
moving them to the copy is structurally impossible, because the record id is
authenticated data the ciphertext is bound to.

So the delete says so first. Every deletion a person confirms — trashing one
note, trashing a selection, delete-forever, emptying the trash — names how
many live notes hold their past under what is going, and can be cancelled;
the four questions and the two exemptions are in
[`trash.md`](trash.md). The answer is
`NoteService.countHistoryDependentsOf`, over `liveDependentsByAncestor` in
[`fork_lineage.dart`](../../lib/notes/domain/fork_lineage.dart), and the same
walk watched per note is what the trash's cards read.

### A trashed copy still links the chain, and a cleared `copy_cause` still depends on the past

```yaml
trap:
  binds:
    - frontend/lib/notes/data/note_repository.dart
    - frontend/lib/notes/domain/fork_lineage.dart
    - frontend/lib/notes/presentation/trash/**
```

Two mistakes, and both look like the obvious thing to write.

**Filtering `trashed_at IS NULL` inside the walk** collapses two rules into
one. Traversing and counting are separate: in `B -> A -> O` a trashed `A` is
not a dependent — it is on its way out and has nothing left to lose — but it
is still the link that makes `B` one, so dropping it from the input loses the
chain. Traverse everything; count only the live.

**Reaching for `watchCopyMarks`** because it is the query that already exists.
It answers a different question at a different depth: it filters on
`copy_cause IS NOT NULL`, which is the *unreviewed* marking, and it joins
exactly one hop. "Keep both" clears the cause and deliberately leaves
`forked_from` alone, so a copy the user has already reviewed still depends on
the original's versions — and marks would silently stop warning about
exactly those.

## The marking is derived from the two notes

`NoteRepository.watchCopyMarks` is one left self-join over `notes`, and its
answer is keyed by **each note the mark is on** — the copy and the note it
forked off both map to the same `NoteCopyMark`, which is what makes the
review reachable from either card and identical from both.

```text
a copy is marked        while its copy_cause is set and it is not trashed
its counterpart         while that copy is live, and only for a conflict --
                        a deleted_elsewhere copy has no counterpart to mark
```

Everything follows from that, and this is the part worth reading twice:

- **keep-one clears both marks by itself**, because it trashes the copy
- **the trash's undo brings the marking back with the note**, so the undo
  undoes the *decision* rather than only the trashing
- **only keep-both needs a write of its own**, because it is the one outcome
  under which nothing else about the two notes changes

A stored second flag would have needed a bookkeeping write at each of those
points, and one of them would eventually have been missed.

## The three outcomes, and the one that is not offered

`ConflictReviewScreen` shows the two notes — side by side past 600 logical
pixels, stacked below it — labelled `Mine` (the edit that had not been sent)
and `Theirs` (the version the account moved on to). What it compares is the
stored preview and the title, not the document: this is a comparison of what
the two say, not a rendering of either.

```text
keep both    clears the cause. Two ordinary notes from here on.
keep mine    writes the copy's content as a new version of the ORIGINAL,
             then trashes the copy.
keep theirs  trashes the copy.
```

**Both keep-one outcomes land on the original**, and that is the decision
under this screen rather than an implementation detail. The original owns the
shared past — pre-fork versions live once, under its id — so resolving onto
it keeps the survivor's whole history, makes the copy always the thing that
goes away, and leaves no `forked_from` dangling because of a user's choice.
Keep-mine carries across what the user wrote (title, document, labels,
colour, pinned, archived) and never what identifies the note (creation time,
rank, its own provenance): the copy's rank was minted at the top of the
account by this device rather than chosen, and inheriting it would move a
note the user only edited.

**There is no merge affordance** — no diff, no three-way merge, no
apply-this-change. A diff would have to run over the editor's document
structure, and a merge nobody can use confidently is worse than three clear
buttons.

## When there is nothing to compare

Every `deleted_elsewhere` copy is in this state by construction, and a
conflict copy joins it once the note it forked off is trashed or purged. The
screen then shows the copy alone and says what happened to what it came from
— never an error, and never a comparison against a note that is not there.
One action, "Got it", which clears the cause and leaves the note.

## Getting there, and getting out

Three ways in, all through `openConflictReview`, because there is no router
here ([ADR-0009](../../../doc/adr/0009-no-router-until-needed.md)):

- the marker on either card — `_CopyMarker`, in
  [`note_card.dart`](../lib/notes/presentation/notes_list/widgets/note_card.dart)
- the strip above the note in the editor, where sync's own strip sits
- the `SnackBar`'s "Review", where there is a single copy to review

**The marker is the tap target and the card is not.** A card opens its note
everywhere else in this app, so the review gets a control of its own rather
than overloading that one. It occupies sync's marker slot at the same size
and gap, and **a card wears at most one marker**: where a note is both a copy
and a record needing sync attention the sync marker wins, because a record
the account will not take is the more urgent thing. Two markers would break
[`note_card_metrics.dart`](../lib/notes/presentation/notes_list/layout/note_card_metrics.dart)'s
height prediction and the cards would overlap
([`notes-list.md`](notes-list.md)).

The copy's vocabulary is deliberately **not** in
`sync/presentation/record_attention_text.dart`. That vocabulary is sync's and
is documented as unable to name note content
([ADR-0024](../../../doc/adr/0024-unapplicable-records-are-quarantined.md)
§9); a copy's cause is the notes domain's own, and lives in
`notes/presentation/conflict_review/note_copy_text.dart`.

Getting out is one path for every outcome: the mark stops arriving, the state
goes to `gone`, and the screen takes itself off. That covers a resolution
made on another device just as well as one made here — both sides are
ordinary synced notes, so the review works wherever the user happens to be,
which is usually not the device that made the copy.
