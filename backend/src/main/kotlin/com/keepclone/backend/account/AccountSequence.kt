package com.keepclone.backend.account

import org.springframework.stereotype.Service
import org.springframework.transaction.annotation.Transactional
import java.util.UUID

/**
 * What this slice will answer about an account's sequence counter, and the
 * whole of it.
 *
 * One question, about one account the caller already named, answered with a
 * boolean: it says nothing about how far the account has got, only whether it
 * has moved past a number the caller was already holding
 * (`doc/adr/0025-backend-slices-own-their-tables.md`).
 */
@Service
class AccountSequence(private val accounts: AccountRepository) {

    /**
     * Whether [accountId] has allocated a sequence above [observedSeq],
     * **holding the account against further allocation until the caller's
     * transaction ends.**
     *
     * The lock is the part that is invisible at the call site and the whole
     * reason this is a published port rather than a field read. A caller uses
     * this as a compare-and-swap over the account as a whole: it acted on a
     * view of the account taken at [observedSeq] and is about to do something
     * destructive on the strength of it. An unlocked read would answer
     * truthfully and then let a push commit between the answer and the act,
     * which closes that gap *nearly* -- and a rail that nearly holds is a
     * different claim from the one on file
     * (`doc/adr/0014-attachments-as-content-addressed-blobs.md`, rail 3).
     *
     * It takes `for no key update` rather than `for update` deliberately.
     * That is the mode `push`'s own `update accounts set last_seq = ...`
     * takes, so the two conflict and a sequence cannot be allocated while
     * this is held; it leaves `for key share` alone, which is what any insert
     * referencing this account acquires, so an insert on the same account is
     * not queued behind a caller of this method. An upload of a new blob
     * still is, and on purpose: it asks [StorageCeiling] for room first, and
     * that read takes this same lock.
     *
     * A caller that reads this outside a transaction gets an honest answer and
     * no lock at all, because the lock is released with the statement -- which
     * is the one way to use this that quietly means nothing.
     */
    @Transactional
    fun hasAdvancedSince(accountId: UUID, observedSeq: Long): Boolean =
        accounts.lockAndReadLastSeq(accountId)?.let { it != observedSeq } ?: false
}
