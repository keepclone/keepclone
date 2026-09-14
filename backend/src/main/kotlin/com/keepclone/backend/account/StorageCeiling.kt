package com.keepclone.backend.account

import org.springframework.stereotype.Service
import org.springframework.transaction.annotation.Propagation
import org.springframework.transaction.annotation.Transactional
import java.time.Instant
import java.util.UUID

/**
 * The reason a write is refused because the account it would land in is
 * full.
 *
 * One code for both writers, defined beside the check rather than in either
 * slice's `dto/`: it says something about the account and nothing about the
 * bytes, and the same bytes are accepted the moment the account frees room
 * (`doc/adr/0035-an-accounts-storage-is-bounded.md` §3). A push names it on
 * each refused snapshot; an upload answers with it as a 507.
 */
const val ACCOUNT_FULL = "account_full"

/** A write that would carry its account past the limit in force. */
class AccountFullException : RuntimeException("account full")

/**
 * What bounds an account at the moment it was asked.
 *
 * [until] is set only when the account's own limit is what applies and it
 * lapses; a limit that comes from the deployment's default has no end.
 */
data class StorageLimit(val bytes: Long, val until: Instant?)

/**
 * Whether an account has room for what a writer is about to store.
 *
 * The figure it compares against is the one `GET /account/storage` answers,
 * asked of the same two ports [AccountStorageService] adds up, so a refusal
 * reads nothing the server did not already hold
 * (`doc/adr/0001-server-never-reads-note-content.md`). The limit is the
 * account's own while it is set and has not lapsed, otherwise the
 * deployment's default, otherwise none.
 *
 * **Only the writers ask it.** Push and upload add bytes; the purges, a
 * blob's delete and key material do not ask at all, because they are how an
 * account gets back under and a ceiling that could refuse them would have
 * no exit (ADR-0035 §4).
 */
@Service
class StorageCeiling(
    private val accounts: AccountRepository,
    private val snapshots: SnapshotStorage,
    private val blobs: BlobStorage,
    private val properties: AccountStorageProperties,
) {

    /**
     * Whether [bytes] more fit in [accountId], **holding the account row
     * until the caller's transaction ends.**
     *
     * The lock is what makes the answer worth acting on. Two writers racing
     * for the last of the room each read the figure without the other's
     * uncommitted row, so without it both would be told yes.
     *
     * The row is read `for no key update` rather than `for update`, and the
     * mode is chosen from both sides. It is the mode push's own
     * `update accounts set last_seq = ...` takes, so it conflicts with
     * another caller of this method and with push's allocation of a
     * sequence. It leaves alone the `for key share` that any insert
     * referencing the account acquires, so a row written without asking --
     * a blob's delete, which writes its marker -- is never queued behind a
     * writer asking for room. `for update` would conflict with that too.
     *
     * The lock is released with the caller's transaction, so the caller has
     * to store what it was told fits inside the same one -- which is why
     * this refuses to run outside a transaction rather than answering with
     * a lock already released.
     *
     * [bytes] is what the write adds, measured as the figure will count it:
     * the UTF-8 octets of an envelope, the length of a blob. Nothing added
     * always fits, so a replayed push or upload is never refused however
     * full the account is, and costs no lock.
     */
    @Transactional(propagation = Propagation.MANDATORY)
    fun roomFor(accountId: UUID, bytes: Long): Boolean {
        if (bytes <= 0) return true
        val row = accounts.lockAndReadStorageLimit(accountId) ?: return true
        val limit = inForce(row.limitBytes, row.limitUntil) ?: return true
        return figureOf(accountId) + bytes <= limit.bytes
    }

    /**
     * [roomFor], for a writer that has nothing to say but a status.
     *
     * @throws AccountFullException when [bytes] do not fit
     */
    @Transactional(propagation = Propagation.MANDATORY)
    fun requireRoom(accountId: UUID, bytes: Long) {
        if (!roomFor(accountId, bytes)) throw AccountFullException()
    }

    /**
     * The limit that applies to [accountId] now, or null when none does.
     *
     * Unlocked: it is what the account is told, not what a write is checked
     * against.
     */
    @Transactional(readOnly = true)
    fun limitOf(accountId: UUID): StorageLimit? {
        val account = accounts.findById(accountId).orElse(null)
        return inForce(account?.storageLimitBytes, account?.storageLimitUntil)
    }

    private fun inForce(bytes: Long?, until: Instant?): StorageLimit? {
        val ownHolds = until == null || until.isAfter(Instant.now())
        if (bytes != null && ownHolds) return StorageLimit(bytes, until)
        val default = properties.defaultBytes ?: return null
        return StorageLimit(default.toBytes(), until = null)
    }

    private fun figureOf(accountId: UUID): Long =
        snapshots.figuresFor(accountId).bytes +
            blobs.figuresFor(accountId).bytes
}
