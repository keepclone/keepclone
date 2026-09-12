package com.keepclone.backend.account

import com.keepclone.backend.account.dto.AccountStorageResponse
import com.keepclone.backend.account.dto.StorageFiguresDto
import org.springframework.stereotype.Service
import org.springframework.transaction.annotation.Transactional
import java.util.UUID

/**
 * What an account holds, added up across everything that stores for it.
 *
 * The only place the total is computed. Each storing slice answers for its
 * own rows through a port declared here -- see [SnapshotStorage] for why
 * that direction is inverted -- and this adds them, so a third kind of
 * stored thing is a third port and one more term, not a rewrite of the
 * question.
 *
 * Nothing here reads content. Both figures come from columns the storing
 * slices keep beside what they describe, and neither statement behind them
 * names `content_json` or `bytes`
 * (`doc/adr/0001-server-never-reads-note-content.md`).
 *
 * Key material is deliberately not counted. It is one row an account cannot
 * work without, and refusing an account for the size of its own keyring
 * would not be a quota.
 *
 * The limit rides on the same answer rather than on an endpoint of its own:
 * a figure is only legible beside what it is held to. Which limit applies is
 * [StorageCeiling]'s to say, since that is what enforces it.
 */
@Service
class AccountStorageService(
    private val snapshots: SnapshotStorage,
    private val blobs: BlobStorage,
    private val ceiling: StorageCeiling,
) {

    /**
     * Both figures and their sum, for one account the caller named, and the
     * limit the sum is held to when one applies.
     */
    @Transactional(readOnly = true)
    fun storageOf(accountId: UUID): AccountStorageResponse {
        val snapshotFigures = snapshots.figuresFor(accountId)
        val blobFigures = blobs.figuresFor(accountId)
        val limit = ceiling.limitOf(accountId)
        return AccountStorageResponse(
            snapshots = snapshotFigures.toDto(),
            blobs = blobFigures.toDto(),
            totalBytes = snapshotFigures.bytes + blobFigures.bytes,
            limitBytes = limit?.bytes,
            limitUntil = limit?.until,
        )
    }
}

private fun StorageFigures.toDto() =
    StorageFiguresDto(count = count, bytes = bytes)
