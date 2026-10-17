package com.keepclone.backend.sync

import org.springframework.stereotype.Service
import org.springframework.transaction.annotation.Transactional
import java.util.UUID

/**
 * A sync call refused because the log it names is not the one the account
 * holds: the server was restored from an older backup. [logId] is the
 * identity the device reads from now on, and the device reads the log again
 * from the start. Carries no message naming the identity, so nothing that
 * logs an exception logs it.
 */
class LogRestartedException(val logId: UUID) : RuntimeException("log restarted")

/** What [LogIdentityCheck.verdict] found. */
sealed interface LogVerdict {
    /** The call goes on; [logId] is the identity it was checked against. */
    data class Current(val logId: UUID) : LogVerdict

    /** The call is refused; [logId] is the identity the device takes. */
    data class Restarted(val logId: UUID) : LogVerdict
}

/**
 * Whether a sync call reads the log its device has been reading, asked
 * before the call reads or writes anything
 * (`doc/adr/0045-a-restored-log-is-found-by-its-identity.md`).
 *
 * **A transaction of its own, ahead of the call's.** A restart found here
 * replaces the identity, and the refusal that tells the device must not
 * take that write with it. Thrown out of the call's own transaction -- as
 * `record_changed` is thrown -- the new identity would roll back with the
 * refused call, and the next device holding the old one would be let in.
 * So this answers a verdict, its transaction commits, and the controller
 * refuses afterwards.
 */
@Service
class LogIdentityCheck(
    private val identities: LogIdentitiesRepository,
    private val snapshots: SnapshotsRepository,
) {

    /**
     * Checks [claimedId], the identity the device holds (null for one that
     * holds none yet), and [highest], the highest position the call names:
     * the device's own `Keepclone-Log-Seen`, a pull's cursor, a checkpoint's
     * `pulled_through_seq` or a delete's `applied_seq`.
     *
     * - Another identity than the account's is refused with the current one,
     *   and changes nothing: the identity was replaced already, and replacing
     *   it again would send every device round a second time.
     * - A position above `accounts.last_seq` is one this log handed out and
     *   lost, since `last_seq` only falls when the database goes back. The
     *   identity is replaced, under the account lock and only once the
     *   position is found above the end again with the lock held: a push
     *   committing meanwhile may have grown the log past it, and a second
     *   call with the same evidence finds the identity already replaced.
     *
     * Reads `last_seq` and this table and nothing else, and stores nothing
     * of what the call named (`doc/adr/0012-blind-append-only-log.md`).
     */
    @Transactional
    fun verdict(accountId: UUID, claimedId: String?, highest: Long): LogVerdict {
        val current = identities.currentOrCreate(accountId)
        if (names(claimedId, current)) return LogVerdict.Restarted(current)
        if (highest <= snapshots.maxSeq(accountId)) {
            return LogVerdict.Current(current)
        }
        snapshots.lockAccount(accountId)
        val locked = identities.current(accountId)
        if (names(claimedId, locked)) return LogVerdict.Restarted(locked)
        if (highest <= snapshots.maxSeq(accountId)) {
            return LogVerdict.Current(locked)
        }
        return LogVerdict.Restarted(identities.replace(accountId))
    }

    /**
     * Whether [claimedId] names a log other than [current]. Compared as
     * text, so an identity that is not a UUID at all is simply another one.
     */
    private fun names(claimedId: String?, current: UUID): Boolean =
        claimedId != null && claimedId != current.toString()
}
