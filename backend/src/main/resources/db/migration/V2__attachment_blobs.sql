-- The attachment store: one row per encrypted blob, addressed by the hash of
-- its own ciphertext (doc/adr/0014-attachments-as-content-addressed-blobs.md).
--
-- Its own table and not a second shape in sync_snapshots, because the shape is
-- different rather than merely bigger: a snapshot is ordered by seq and
-- versioned, while a blob is immutable, has no versions and nothing to order,
-- and dedup wants the hash itself as the key. Paging the log by row count with
-- blobs in it would also make one pull page hundreds of megabytes.
--
-- attachment/'s table (doc/adr/0025-backend-slices-own-their-tables.md), and
-- BlobsRepository is the only way to it.

create table attachment_blobs (
    account_id      uuid        not null references accounts (id) on delete cascade,
    -- The SHA-256 of `bytes`, lowercase hex, named by the client and verified
    -- here before the row is written. Scoping it by account is what makes the
    -- isolation structural: two accounts encrypting one image use different
    -- keys, so they produce different ciphertext and share no row, and there
    -- is no cross-account delete and no confirmation-of-file oracle.
    ciphertext_hash varchar(64) not null,
    -- Never parsed, sniffed, transformed, compressed, indexed or logged. The
    -- only thing this server ever computes over these bytes is the hash above,
    -- which checks an address rather than reading content
    -- (doc/adr/0001-server-never-reads-note-content.md).
    bytes           bytea       not null,
    -- Denormalised on purpose. Collection lists the whole stored set and a
    -- quota sums it, and both want byte counts rather than bytes: a statement
    -- that never names `bytes` is a property the next reader can check by eye,
    -- where octet_length(bytes) is a claim about when Postgres detoasts.
    size_bytes      integer     not null,
    -- What the grace-window rail reads: the server refuses to collect a blob
    -- younger than the window, which is what covers a sibling that has stored
    -- a blob and not yet pushed the note referencing it. An upload consumes no
    -- seq, so the account-sequence rail cannot see one (ADR-0014 r6).
    --
    -- Refreshed by a re-upload of bytes already stored, which is the one write
    -- this otherwise append-and-delete table ever makes to an existing row.
    -- Attaching an image the account already holds is exactly the case that
    -- rail exists for, and leaving the timestamp alone would be a hole in it.
    created_at      timestamptz not null default now(),
    -- The content address, scoped by account (ADR-0014 r3). Also the keyset
    -- index the listing pages on, which is why there is no second index here.
    primary key (account_id, ciphertext_hash)
);

-- Note what is absent, and that it is permanent. There is no record_id, no
-- note_id, no reference count and no device id: which note holds a blob is
-- readable only from an encrypted document, so it is knowledge only the client
-- has (ADR-0014 r4, r8). A column here that attributed a blob to a note would
-- be the server reading content by another route -- which is why the account
-- and per-record byte sums this table supports are blind, and why "how much
-- does this note hold, blobs included" is permanently a client-side join.

-- Ciphertext does not compress, so the default `extended` storage spends a
-- compression pass on every insert that cannot win. `external` keeps
-- out-of-line storage and skips the attempt.
alter table attachment_blobs alter column bytes set storage external;
