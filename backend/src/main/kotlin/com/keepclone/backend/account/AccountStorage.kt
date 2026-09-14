package com.keepclone.backend.account

import java.util.UUID

/**
 * How many things of one kind an account holds, and what they cost.
 *
 * Both numbers are blind. The count is over rows and the sum is over a
 * column each storing slice keeps beside the thing it describes, so
 * producing either reads no content
 * (`doc/adr/0001-server-never-reads-note-content.md`).
 *
 * [bytes] is what is stored, not what a client sent: it counts the
 * encrypted envelope, which is the only form this side ever holds.
 */
data class StorageFigures(val count: Long, val bytes: Long)

/**
 * What an account's snapshots cost, answered by the slice that stores them.
 *
 * **Declared here and implemented in `sync/`, which is the reverse of every
 * other port on this side** — elsewhere the provider publishes the class and
 * the consumer imports it
 * (`doc/adr/0025-backend-slices-own-their-tables.md`). The ordinary
 * direction is not available: `attachment/` already imports `account/` for
 * [StorageCeiling] and [AccountFullException], because an upload asks for
 * room and is refused with them, so an `account -> attachment` edge would
 * close the package cycle that decision exists to prevent, and an
 * `account -> sync` edge would be the first arrow ever pointing into
 * `sync/`. Inverting both ports leaves every arrow pointing at `account/`.
 *
 * So this is not a class waiting to be tidied into `sync/`. Moving it there
 * restores the cycle, and only `cairn arch check` would say so.
 *
 * Why `account/` at all: a quota is a fact about an account, so the slice
 * that *is* the account owns the question of what one holds. It does not
 * own either answer.
 */
interface SnapshotStorage {

    /** What [accountId]'s snapshot log holds, and what it costs. */
    fun figuresFor(accountId: UUID): StorageFigures
}

/**
 * What an account's attachment blobs cost, answered by the slice that
 * stores them.
 *
 * Declared here for the reason [SnapshotStorage] is, and implemented in
 * `attachment/`. It answers bytes and never says which note holds them:
 * that needs the reference set only a client can read, and no column here
 * or in `attachment_blobs` will ever make the server able to say it
 * (`doc/adr/0014-attachments-as-content-addressed-blobs.md` r4, r8).
 */
interface BlobStorage {

    /** What [accountId]'s stored blobs come to, without reading one. */
    fun figuresFor(accountId: UUID): StorageFigures
}
