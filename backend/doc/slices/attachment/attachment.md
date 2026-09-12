# attachment — the blob store, and the two rails over it

Uploading, fetching, listing and collecting an account's encrypted
attachments. It owns `attachment_blobs`, and `BlobsRepository` is the only
way to it.

```text
AttachmentController      PUT/GET/list/collect under /attachment/blobs
AttachmentService         the cap, the hash check, the storage limit, the
                          two server-side rails
BlobsRepository           attachment_blobs, JdbcClient and plain SQL
AttachmentProperties      the cap, the grace window, the page size
dto/                      the hash pattern, the wire shapes, the codes
```

## Why this is not a second table in `sync/`

The principle is shared — an opaque blob this server never opens — and the
shape is not. A snapshot is ordered by `seq` and versioned; a blob is
immutable, has no versions and nothing to order, its key is its own content
hash, and it has its own URL space. `sync/` is the log and the cursors over
it, and paging that log by row count with blobs in it would make one `pull`
page hundreds of megabytes
([ADR-0014](../../../../doc/adr/0014-attachments-as-content-addressed-blobs.md),
[ADR-0025](../../../../doc/adr/0025-backend-slices-own-their-tables.md)).

Nothing here imports `sync/`, and nothing in `sync/` knows this slice
exists. The two things this slice needs from elsewhere are
`accounts.last_seq` and the account's storage limit, and they arrive
through `account/`'s `AccountSequence` and `StorageCeiling` rather than by
reaching into a table.

## The rules that live here

**The server never reads a blob.** The only thing ever computed over the
bytes is the SHA-256 that checks the address they were sent to, which is a
checksum over ciphertext and not a read of content
([ADR-0001](../../../../doc/adr/0001-server-never-reads-note-content.md)).
Nothing sniffs a content type, compresses, thumbnails, indexes or logs a
body, and the `Content-Type` on the way out is a constant.

**The client names the address and this side verifies it.** `PUT
/attachment/blobs/{hash}` with the bytes as the body, refused with
`hash_mismatch` when they hash to something else. The client holds the hash
before it uploads either way — it is what the note record points at
([ADR-0034](../../../../doc/adr/0034-attachments-are-a-list-on-the-note-record.md))
— and a PUT to a known URL is idempotent by construction, which is what a
lost ack needs.

**A dedup hit is not a no-op.** Re-uploading bytes the account already holds
answers 200 rather than 201 and refreshes `created_at`, so the grace window
protects that blob again. Attaching an image the account already has is
exactly the case that window exists for, and leaving the timestamp alone
would be a hole in it.

**A new blob has to fit the account's storage limit.** After the body is
read and its hash checked, a blob the account does not hold yet is checked
against the limit and written in one short transaction, and refused with
**507** `account_full` when it does not fit
([ADR-0035](../../../../doc/adr/0035-an-accounts-storage-is-bounded.md)).
The check holds the account row until the insert commits, so two uploads
racing for the last of the room cannot both be stored. A dedup hit is never
refused and stays the one unlocked statement it was: it adds nothing, and
refusing it would hold back a note whose attachment is already here. The
read stays outside the transaction, for the reason `upload` is not
`@Transactional` at all.

**The cap is enforced by the read.** The body is read one byte past the
ceiling and refused there. `Content-Length` is the cheap first refusal for
an honest client; a client that sends a wrong length or a chunked body with
none must still be refused with nothing stored, which only the bounded read
guarantees.

**The listing never names `bytes`.** It is what a collecting device
subtracts its reference set from, so it walks every blob the account has;
`size_bytes` is stored precisely so that answering costs no bytes.

## The two rails that live on this side

Collection has four rails and this slice holds the last two
([ADR-0014](../../../../doc/adr/0014-attachments-as-content-addressed-blobs.md)).
The first two are the device's and belong to the client.

**Rail 3 — the account has not moved.** `POST /attachment/blobs:collect`
carries the `seq` the proposing device had pulled up to. The whole proposal
is refused with **409** `account_seq_moved` if the account has allocated
anything since, because a note written in that gap carries references this
device never saw. The check is a *locking* read of the account row and
holds it for the rest of the transaction, so a push cannot allocate a
sequence between the answer and the delete — without that it closes the gap
*nearly*, which is a different claim from the one on file.

**Rail 4 — the blob is old enough.** The grace window is a predicate inside
the delete statement, so no blob's timestamp is read out and the refusal is
atomic with the removal. It exists because an upload consumes no `seq` and
rail 3 therefore cannot see a sibling that has stored a blob and not yet
pushed the note referencing it.

Beyond the window the race is not prevented and heals instead: a device
pins what it attached until the server confirms it, and re-uploads a blob
the server no longer has — which is what the 404's `blob_not_found` code is
for.

## A second port, in the other direction

`AttachmentBlobStorage` implements `account.BlobStorage`: what an account's
blobs come to, summed over `size_bytes` and never over `bytes`, for
`GET /account/storage`. The edge to `account/` is the one already here for
`AccountSequence` — what is unusual is that the class being implemented
lives on the other side of it.

The port is declared in `account/` because the ordinary direction would
close a cycle against that existing edge
([ADR-0025](../../../../doc/adr/0025-backend-slices-own-their-tables.md),
2026-09-10). `account/account.md` carries the argument; it is repeated here
because nothing at the call site says it, and "tidying" the interface into
this package is what would undo it.

## What this table may never learn

`attachment_blobs` carries no `record_id`, no note id, no reference count
and no device id, and no column that would amount to one may be added.
Which note holds a blob is readable only from an encrypted document, so it
is the client's knowledge and stays there (ADR-0014 r4 and r8). The byte
sums this table supports — per account, and per record over the snapshot log
— are blind and exact, and both are now answered: `GET /account/storage`
sums this table and the log, and `records:fetch` says what one record's
history costs. Neither can be joined into "what does this note hold, blobs
included", which is permanently a client-side join and why per-note figures
do not sum to the account total.

## What a change here obliges

A check in `backend/tool/smoke_test.py` for any new endpoint or guarantee,
per the backend rules, and the same two-account isolation check every other
route carries. A new refusal is a code in `dto/` and a line in
`ApiExceptionHandler`, never prose that varies with its wording.
