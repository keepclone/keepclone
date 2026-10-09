# Where keepclone behaves differently from Google Keep

Google Keep is the reference this app is measured against, so a
behaviour that differs from it on purpose is written down here, once,
with a link to where the detail and the reason live. Everything not on
this page is meant to behave as Keep does; a difference found that is
not here is a bug until someone decides otherwise.

**What belongs here:** a behaviour a Keep user would notice, chosen to
differ — by the maintainer, or accepted by the maintainer when it was
found. **What does not:** a feature not built yet (the board), a
platform difference of one shell, and a bug.

## When two devices edit the same text or item at the same time

keepclone merges concurrent edits with a CRDT
([ADR-0039](adr/0039-a-note-is-a-crdt-document-of-our-own.md)); Keep
most likely uses operational transformation. **So when two devices
change the same text or the same checklist item at the same time, the
result can differ from Keep's, depending on the situation.** On the
happy path — no concurrent edits of the same text or item — keepclone
aims to match Keep exactly. Both converge: every device ends up with
the same note. What differs is which of two concurrent intentions the
merged note reflects.

This entry is not exhaustive. Examples the maintainer checked against
Keep:

- **A character typed into a line another device deleted is kept.**
  From "line1 / line2 / line3", one device types a letter into each
  word while the other deletes line2: ours "Aliane1aBxb", Keep
  "Aliane1aBb" ([`one-text.md`](adr/0039-a-note-is-a-crdt-document-of-our-own/one-text.md),
  "A known difference from Keep").
- **Two devices typing the first item of an empty checklist merge into
  one item.** One of them offline, one types "mobile" and the other
  "web": ours is one item "mobileweb" (the order follows the devices),
  where Keep keeps one of the two texts. Nothing concurrent is hidden.
- **A family nested on one device and dragged on the other lands in
  either place, but stays together.** Ours puts the item and its nested
  items at one of the two places, the same on both devices, by the
  CRDT's order; Keep let the offline device win
  ([`document.md`](../core/doc/architecture/document.md), "What two
  devices converge to").

## A device back after more than ninety days keeps its edits as a copy

An account keeps ninety days of a note's history. **A device that edited
a note offline, and comes back after the note's history has moved on by
more than ninety days, does not merge that edit: it keeps its version of
the note as a new note beside it**, carrying which note it was copied
from, and the note itself reads as the account has it. The user is told
and not asked. A device back sooner merges as any other does, and one
that edited nothing while away just catches up. The ninety days bound
what a note's checkpoint carries
([ADR-0040](adr/0040-notes-sync-as-encrypted-deltas-and-checkpoints.md);
[`sync-loop.md`](architecture/sync-loop.md#forks-a-device-back-after-the-horizon-keeps-its-edit-as-a-copy)).

## Text deleted from a note stays in its history for up to ninety days

Neither app offers the user a history or a version view of a note: Keep
has none
([ADR-0040](adr/0040-notes-sync-as-encrypted-deltas-and-checkpoints.md),
"History"), and this app's ninety days are not a feature offered to the
user either — they are what a far-behind device merges against, and past
them that device forks a copy. **The difference is what that history
holds while it lasts: text deleted from a note is still in the note until
the horizon passes it, up to ninety days after it was deleted.** The
server learns nothing from it, because what it stores is ciphertext it
never reads ([ADR-0001](adr/0001-server-never-reads-note-content.md)) —
but any device holding the account's keys can read the deleted text back
out of the note it was deleted from
([`history.md`](architecture/history.md)).

Deleting a **label** for good is not like that: the name goes at once and
completely, from the server's rows as well as the devices', because that
removal is a promise made to the user where editing text is not
([`security.md`](security.md), "Deleting a label for good removes its
name").

## Numbered lists: Enter, Enter, Backspace keeps the later number

On "1. a / 2. b| / 3. c", pressing Enter makes "3. " and renumbers the
line below to "4. c"; a second Enter on the empty "3. " ends the list;
Backspace then joins the empty line away. **Ours leaves "2. b|" followed
by "4. c". Keep leaves "3. " and an empty line before "4. c".** The
first Enter's renumbering is committed text, and neither ending the
list nor the backspace counts the numbers again; the maintainer kept it
on review of F097
([`document.md`](../core/doc/architecture/document.md), "Markers, and
the backspace that takes an automatic edit back").

## Pasting several lines into a ticked item makes ticked items

Pasting text with line breaks into a ticked checklist item: **Keep joins
the first line to the item and makes every further line an unticked
item, while the ticked item goes on rendering ticked in the unticked
section. Ours makes every further line a ticked item**, as a return on
a ticked item does on both, so a ticked item never holds an unticked
one. The maintainer judged Keep's result a bug and chose consistency on
review of F097
([`document.md`](../core/doc/architecture/document.md), "Checkboxes").

## A trashed or locked note's text can be selected

Keep does not let you select the text of a trashed note. This app lets
you select and copy the text of a note it will not let you edit: one in
the trash, or one it locked because it could not read the note again
or could not store a change to it. Such a note can hold text worth
copying out: a kept copy's (a note the sync made when two devices'
edits could not be joined), or a change the app never stored. Keep has
neither, so it has no need for this. The editor's fields turn
read-only there, not unselectable
([`editor.md`](../mobile/doc/architecture/editor.md#a-locked-notes-fields-turn-read-only-not-unselectable)).
