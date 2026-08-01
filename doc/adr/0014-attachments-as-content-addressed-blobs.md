# ADR-0014: Attachments are content-addressed blobs, not inlined content

- **Status:** Accepted
- **Decided:** 2026-08-01
- **Status of implementation:** designed, not built

Images and voice recordings are encrypted client-side, uploaded once to
their own endpoint, and referenced from the document by hash. They do not
live inside `content_json`, and they do not share the snapshot table.

Key: `(account_id, ciphertext_hash)`.

## Why not inline them

Inlining multiplies every number in the system by a thousand. Under
[ADR-0011](0011-one-snapshot-per-note.md) a metadata write re-uploads the
whole note, which is trivial at ~1.5 KB and untenable at 2 MB; and full
history ([ADR-0016](0016-snapshot-cadence-and-retention.md)) would retain
every version of every blob. Content-addressing keeps note snapshots in the
low KB permanently, whatever the attachment is.

## Why a separate table

The principle is shared with the snapshot log — an opaque blob the server
never opens — but the shape is not:

- **Different key.** A snapshot is ordered by `seq` and versioned; an
  attachment is immutable, has no versions, and nothing to order.
- **Dedup needs the hash as the key**, so the same image survives fifty
  edits of a note as one stored blob.
- **`pull` would break.** Paging by row count means one page could be
  hundreds of megabytes, and a device syncing text should not download every
  voice memo. Documents reference blobs; clients fetch them lazily.
- **Storage type.** `bytea` or object storage with range requests, not
  base64 in a `text` column at a 33% penalty.

## Hash the ciphertext, not the plaintext

Two accounts encrypting the same image use different keys, so they produce
different ciphertext and different hashes — there is no shared blob and no
cross-account delete. Hashing the plaintext (or convergent encryption) would
restore cross-account dedup that is worthless for a personal notes app,
while handing the server a confirmation-of-file oracle.

Scoping the key by `account_id` makes that isolation structural rather than
a property we are trusting the crypto to provide.

## Garbage collection

Only the client can see which hashes an encrypted document references, so
the client identifies orphans and asks the server to delete them — the same
division of labour as note deletion
([ADR-0013](0013-deletion-via-tombstone-and-purge.md)): the client decides,
the server executes without understanding.
