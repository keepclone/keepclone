-- What one snapshot costs, stored beside it so that answering "how much does
-- this account hold" never reads what it holds
-- (doc/adr/0016-snapshot-cadence-and-retention.md,
-- doc/adr/0001-server-never-reads-note-content.md).
--
-- Generated rather than written by the insert. `size_bytes` on
-- attachment_blobs is the same denormalisation argued one migration earlier,
-- and it is a plain column because a blob's bytes arrive in one piece and are
-- never rewritten; this table is append-only and pushed to by a client, so a
-- second definition of the same number -- one in the insert, one in the value
-- -- would be kept in step by nothing. Postgres maintains this one, so it
-- cannot drift from the content it describes and there is no write path to
-- keep honest. Nothing outside this line ever names content_json to get a
-- size.
--
-- `octet_length` and not `length`: bytes are what a quota is denominated in,
-- and the two differ the moment a payload is not ASCII. The `aead-1` envelope
-- is base64url inside JSON and so is ASCII today (doc/encryption.md) -- which
-- makes this a choice about what the column *means* rather than a difference
-- anything can currently observe.
--
-- Null on a tombstone, exactly as content_json is, which is what lets a count
-- over this column mean "versions carrying content" without a second
-- predicate.
alter table sync_snapshots
    add column content_bytes integer
        generated always as (octet_length(content_json)) stored;

-- The account and per-record sums read (account_id, record_id) and then want
-- the size; without the size in the index every matching row is a heap fetch,
-- and the value it fetches is on the TOAST-able column this exists to avoid
-- touching. `include` carries it as a payload rather than a key -- nothing
-- ever orders or ranges over a byte count.
--
-- Recreated rather than amended in V1: an applied migration is immutable
-- (backend/CLAUDE.md). The definition is otherwise unchanged, and it still
-- covers pull's keyset scan, the head group-by and fetch-by-id.
drop index idx_sync_snapshots_account_record;
create index idx_sync_snapshots_account_record
    on sync_snapshots (account_id, record_id, seq) include (content_bytes);
