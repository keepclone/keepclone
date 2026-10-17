-- Which log each account's devices are reading: an identity the server
-- gives the log and replaces when the log turns out to have gone back
-- (doc/adr/0045-a-restored-log-is-found-by-its-identity.md).
--
-- The server cannot tell on its own that it was restored from an older
-- backup: everything it could remember is in the database the restore
-- replaced. Its devices can. Every sync call names the identity the device
-- holds and the highest position it has heard in that log, and a position
-- above accounts.last_seq is a position this log handed out and then lost.
-- The first device to show one makes the server replace the identity, and
-- every device still holding the old one is told by that alone, however far
-- the log has grown again since.
--
-- sync's own table (doc/adr/0025-backend-slices-own-their-tables.md), and
-- not a column beside accounts.last_seq: sync writing last_seq is the one
-- write it makes into a table it does not own, and it stays the only one.
-- A random value rather than a counter: a counter restored with the rest of
-- a backup would hand out again an identity devices already hold.
--
-- One row per account, created the first time a sync call needs it. It
-- says nothing about a device or a time: what was restored, and when, is
-- not written anywhere, and the identity is never logged.
create table sync_log_identities (
    account_id uuid primary key references accounts (id) on delete cascade,
    log_id     uuid not null
);
