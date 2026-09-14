-- A deleted blob leaves a marker at its address
-- (doc/adr/0014-attachments-as-content-addressed-blobs.md §5).
--
-- Deleting is an act a device performs: it removes a picture, or forgets a
-- note, and says which addresses go. The bytes go at once, and the row stays
-- behind in an explicit deleted state, holding no bytes and counting 0 bytes.
-- A marker refuses an upload, because the only bytes that can still arrive at
-- that address are the deleted ones, from a device that has not heard of the
-- delete yet -- accepting them would bring back storage the user freed
-- (ADR-0014 r12). A download of one answers "deleted", which a device has to
-- tell apart from "not found": that one says upload again, this one says stop
-- asking.
--
-- A state on the row and not a table of its own. An upload and a download
-- each stay one lookup, and the primary key is what serialises a delete
-- racing an upload of the same address: whichever inserts second conflicts
-- with the first. It is the shape a purged note's final row already has in
-- sync_snapshots (doc/adr/0013-deletion-via-tombstone-and-purge.md): a row
-- blanked in place rather than removed, because its absence would mean
-- something else.
--
-- Nothing bounds how many markers an account accumulates except the reverse
-- proxy's request rate; each is an address and a flag. Like everything else
-- on this table, a marker names no note, no record, no device and no time
-- (ADR-0014 r4, r8).

alter table attachment_blobs
    add column deleted boolean not null default false;

alter table attachment_blobs
    alter column bytes drop not null;

-- The state is explicit, and the check keeps the other two columns honest
-- about it: a marker has no bytes and costs nothing, so the figure sums
-- size_bytes unchanged and no statement has to know that a zero length is a
-- marker.
alter table attachment_blobs
    add constraint attachment_blobs_marker_holds_nothing check (
        (deleted and bytes is null and size_bytes = 0)
        or (not deleted and bytes is not null)
    );

-- Read by nothing any more. It was the age the collection sweep's grace
-- window compared against, and the sweep is gone: nothing infers that a blob
-- is unreferenced, so nothing has to protect a young one from that inference.
alter table attachment_blobs
    drop column created_at;
