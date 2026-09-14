package com.keepclone.backend.attachment

import com.keepclone.backend.account.BlobStorage
import com.keepclone.backend.account.StorageFigures
import org.springframework.stereotype.Service
import org.springframework.transaction.annotation.Transactional
import java.util.UUID

/**
 * The blob store's answer to what an account's attachments cost.
 *
 * The port it implements is declared in `account/`; [BlobStorage] says why
 * that direction is inverted. This slice already imports `account/` for
 * `StorageCeiling`, which an upload asks for room, so the edge itself is not
 * new -- only the shape of it, where the class being implemented lives on
 * the other side.
 *
 * It answers bytes and never says which note holds them: that needs the
 * reference set only a client can read
 * (`doc/adr/0014-attachments-as-content-addressed-blobs.md` r4, r8).
 */
@Service
class AttachmentBlobStorage(
    private val blobs: BlobsRepository,
) : BlobStorage {

    @Transactional(readOnly = true)
    override fun figuresFor(accountId: UUID): StorageFigures =
        blobs.storageFigures(accountId)
}
