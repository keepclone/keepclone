# What's not here (yet)

Reminders, background images, FTS search. A note's *colour* is built
([ADR-0033](../../../doc/adr/0033-note-colour-is-a-hex-rendered-per-brightness.md));
the image behind one is not, and is out of scope. Concurrent edits fork
and keep both sides, and reviewing a copy is built too — compare the two,
keep both, keep one ([`conflict-review.md`](conflict-review.md)). Merging by
hand is not missing but declined: three clear buttons beat a merge nobody can
use confidently.
Background sync is not missing but declined
([ADR-0021](../../../doc/adr/0021-foreground-sync-and-best-effort-delivery.md));
what is genuinely unbuilt is the exit push that decision relies on, and the
scheduled job that would make delivery independent of the app being opened.
Deletion is built end to end
([ADR-0013](../../../doc/adr/0013-deletion-via-tombstone-and-purge.md)) — the
editor's delete, trashing, retention, the purge, the rejoin filtering
([`rejoining-an-account.md`](rejoining-an-account.md)), and the trash screen
to restore from, delete forever from or empty.
Manual ordering is built
([ADR-0015](../../../doc/adr/0015-ordering-via-rank-strings.md)): every note
is minted with a rank, the notes list starts on that order, and a held press
drags a card into a new one ([`notes-list.md`](notes-list.md)). What is left
of that decision is the rebalance, which shortens the rank strings again and
which nothing calls.

Attachments are built end to end for **pictures**: bytes are sealed, cached,
delivered on a transfer pass beside the flush — a note goes out without
waiting for them — and every picture a note names is downloaded after the
notes, newest first (on the web, only what something draws), a note names
them on its record, the editor and the card draw them, and the add sheet puts
one there from the camera or the gallery
([`attachments.md`](attachments.md),
[ADR-0014](../../../doc/adr/0014-attachments-as-content-addressed-blobs.md),
[ADR-0034](../../../doc/adr/0034-attachments-are-a-list-on-the-note-record.md)).
Removing a picture deletes its blob on the device and on the account, and so
does a note leaving the device; a picture another device removed leaves this
device once that edit arrives. A drawing and a voice recording are not
built, and neither is downloading only on Wi-Fi.
See [`doc/prototype.md`](../../../doc/prototype.md) for the fuller picture.
