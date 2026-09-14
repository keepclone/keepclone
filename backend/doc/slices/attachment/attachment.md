# attachment — the blob store, and the markers deleted blobs leave

Uploading, fetching and deleting an account's encrypted attachments. It owns
`attachment_blobs`, and `BlobsRepository` is the only way to it.

```text
AttachmentController      PUT/GET/DELETE under /attachment/blobs/{hash}
AttachmentService         the cap, the hash check, the storage limit, the
                          marker
BlobsRepository           attachment_blobs, JdbcClient and plain SQL
AttachmentProperties      the cap
dto/                      the hash pattern, the wire shape, the codes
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
exists. The one thing this slice needs from elsewhere is the account's
storage limit, and it arrives through `account/`'s `StorageCeiling` rather
than by reaching into a table.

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

**A replayed upload writes nothing.** Re-uploading bytes the account already
holds answers 200 rather than 201 and leaves the row as it found it. An
attachment belongs to one note and is sealed under a key of its own, so the
same address arriving twice is the same upload after a lost ack, never a
second picture
([ADR-0014](../../../../doc/adr/0014-attachments-as-content-addressed-blobs.md)
§4).

**A new blob has to fit the account's storage limit.** After the body is
read and its hash checked, a blob the account does not hold yet is checked
against the limit and written in one short transaction, and refused with
**507** `account_full` when it does not fit
([ADR-0035](../../../../doc/adr/0035-an-accounts-storage-is-bounded.md)).
The check holds the account row until the insert commits, so two uploads
racing for the last of the room cannot both be stored. A replay is never
refused and never takes the lock: it adds nothing. An address a device
deleted is refused before the ceiling is asked, since no amount of room lets
those bytes in. The read stays outside the transaction, for the reason
`upload` is not `@Transactional` at all.

**The cap is enforced by the read.** The body is read one byte past the
ceiling and refused there. `Content-Length` is the cheap first refusal for
an honest client; a client that sends a wrong length or a chunked body with
none must still be refused with nothing stored, which only the bounded read
guarantees.

## Deleting, and the marker it leaves

**Which blobs go is the device's to say.** A device that removes a picture,
or forgets a note, sends `DELETE /attachment/blobs/{hash}` for each address
that goes; only a client can read which blobs a note names, so nothing here
works out that a blob is unreferenced
([ADR-0014](../../../../doc/adr/0014-attachments-as-content-addressed-blobs.md)
§5). There is no listing and no proposal to guard.

**A delete answers 204 whatever it finds.** A stored blob is blanked into a
marker, a marker is left alone, and an address never stored gets a marker
too — it is the picture removed while its upload was still out. Every device
that forgets the same note may send the same deletes, and none of them has
anything to be told the first one was not.

**A marker refuses the address.** A download answers **410** `blob_deleted`
rather than the 404 an address never stored gets, and an upload answers the
same 410 and stores nothing. The only bytes that can arrive at a deleted
address are the deleted ones, from a device that has not heard of the delete
yet; accepting them would bring back storage the user freed (ADR-0014 r12).
The 404 and the 410 tell a device opposite things — ask again later, or stop
asking — which is why they are two codes.

**A delete never asks the ceiling, and takes no lock on the account.** It is
how a full account gets room back
([ADR-0035](../../../../doc/adr/0035-an-accounts-storage-is-bounded.md) §4).
Its one statement is an upsert over the primary key, and that key is what
orders it against an upload of the same address —
[`../../architecture/persistence.md`](../../architecture/persistence.md) has
the trap about keeping it that way.

**The storage figure counts live rows.** A marker holds no bytes and a
`size_bytes` of 0, and the check constraint on the table keeps it that way;
the count leaves it out, since a marker is a fact about an address rather
than a blob.

## A second port, in the other direction

`AttachmentBlobStorage` implements `account.BlobStorage`: what an account's
blobs come to, summed over `size_bytes` and never over `bytes`, for
`GET /account/storage`. The edge to `account/` is the one already here for
`StorageCeiling` — what is unusual is that the class being implemented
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
included", which is permanently a client-side join. Because an attachment
belongs to one note, that join is exact, and the notes add up to the account
total.

A marker changes none of this. It is an address and a flag, and names no
note, no record, no device and no time.

## What a change here obliges

A check in `backend/tool/smoke_test.py` for any new endpoint or guarantee,
per the backend rules, and the same two-account isolation check every other
route carries. A new refusal is a code in `dto/` and a line in
`ApiExceptionHandler`, never prose that varies with its wording.
