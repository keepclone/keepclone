package com.keepclone.backend.sync

import com.keepclone.backend.account.SnapshotStorage
import com.keepclone.backend.account.StorageFigures
import org.springframework.stereotype.Service
import org.springframework.transaction.annotation.Transactional
import java.util.UUID

/**
 * Sync's answer to what an account's snapshots cost.
 *
 * **The port is `account/`'s and the implementation is here**, which is the
 * reverse of every other edge on this side and is deliberate:
 * `SnapshotStorage` says why. The short version is that the arrow has to
 * point out of `sync/` because nothing may point into it, and out of
 * `attachment/` because `attachment -> account` already exists and the
 * reverse would close a cycle
 * (`doc/adr/0025-backend-slices-own-their-tables.md`).
 *
 * A separate class from [SyncService] rather than an interface bolted onto
 * it: what `account/` may ask sync is this one question, and a port that is
 * also the slice's own service is a port that grows by accident.
 */
@Service
class SyncSnapshotStorage(
    private val snapshots: SnapshotsRepository,
) : SnapshotStorage {

    @Transactional(readOnly = true)
    override fun figuresFor(accountId: UUID): StorageFigures =
        snapshots.storageFigures(accountId)
}
