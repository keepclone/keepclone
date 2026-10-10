package com.keepclone.backend.sync

import com.keepclone.backend.account.StorageFigures
import org.springframework.jdbc.core.simple.JdbcClient
import org.springframework.stereotype.Repository
import java.sql.ResultSet
import java.util.UUID

data class Snapshot(
    val seq: Long,
    val recordId: String,
    val contentJson: String?,
    val deleted: Boolean,
    val clientChangeId: UUID,
    val kind: String?,
)

/**
 * A row as a push hands it over, before the log has given it a sequence.
 *
 * [kind] is `checkpoint` or `delta`; `SyncService.push` checks it before
 * building one, and the table's constraint refuses anything it missed. A
 * checkpoint's `pulled_through_seq` is not here: the push uses it to compact
 * and the log never holds it.
 */
data class NewSnapshot(
    val recordId: String,
    val contentJson: String,
    val clientChangeId: UUID,
    val kind: String,
)

/**
 * The columns both read paths select, in one place so they cannot drift.
 */
private const val SNAPSHOT_COLUMNS =
    "s.seq, s.record_id, s.content_json, s.deleted, s.client_change_id, s.kind"

/**
 * True when the row aliased `s` is a checkpoint a later checkpoint of the
 * same record supersedes.
 *
 * The one thing both read paths leave out. A record is its newest
 * checkpoint and the deltas still stored: compaction deleted every delta
 * the newest checkpoint holds, and a checkpoint is only stored when its
 * writer had pulled the one before it (`SyncService.positionRefusal`), so
 * the older checkpoints kept beside it are history a device never needs to
 * rebuild the record. Reads `kind` and `seq` and nothing else
 * (`doc/adr/0001-server-never-reads-note-content.md`).
 *
 * Safe across pages: a checkpoint left out lies before the one that
 * supersedes it, which the caller reaches on a later page or finds
 * superseded in turn by one it reaches.
 */
private const val SUPERSEDED = """
    (s.kind = 'checkpoint' and exists (
        select 1 from sync_snapshots c
        where c.account_id = s.account_id
          and c.record_id = s.record_id
          and c.kind = 'checkpoint'
          and c.seq > s.seq
    ))
"""

/**
 * The `sync_snapshots` table: the snapshot log, and the backend's actual
 * job. Append-only but for the purges and [compact].
 *
 * Plain SQL rather than JPA because the operations it needs are ones JPA
 * cannot express: `insert ... on conflict do nothing returning` in one round
 * trip, keyset scans, and a purge whose safety rail is a correlated
 * group-by. Nothing here is ever navigated as an object graph, so an entity
 * mapping would only be ceremony.
 *
 * Every method takes `accountId` and filters by it. That is not a
 * convention, it is the whole of the isolation story.
 *
 * A list of ids or seqs from a request is bound as one array and matched
 * with `= any(...)`, never as `in (:list)`: `JdbcClient` turns a list into
 * one parameter per element, and the driver refuses a statement with more
 * than 65,535, which a device owing that many records would send
 * (`backend/doc/architecture/persistence.md`).
 */
@Repository
class SnapshotsRepository(private val jdbc: JdbcClient) {

    /**
     * Serializes writes within one account for the duration of the caller's
     * transaction.
     *
     * Sequence numbers must be handed out in commit order: a client that saw
     * a higher sequence commit first would advance its cursor past a change
     * it never received, and lose it silently. Locking per account makes the
     * two orders equal. Contention is irrelevant at one account's handful of
     * devices.
     *
     * Every method below that allocates a sequence assumes this lock is
     * already held.
     */
    fun lockAccount(accountId: UUID) {
        // pg_advisory_xact_lock returns void, so the row is read untyped
        // rather than coerced into a value that does not exist.
        jdbc.sql("select pg_advisory_xact_lock(hashtextextended(cast(:accountId as text), 0))")
            .param("accountId", accountId.toString())
            .query()
            .listOfRows()
    }

    /**
     * Allocates the next sequence for [accountId].
     *
     * Bumps `accounts.last_seq` and returns it post-increment, so the value
     * is the sequence just handed out and the column afterwards names the
     * highest one allocated -- not the next free one.
     *
     * Deliberately a counter column and not a Postgres sequence: a sequence
     * does not roll back, so a failed push would burn numbers and leave a
     * hole indistinguishable from another device's write. This rolls back
     * with its transaction, which is what keeps allocation contiguous and
     * makes the client's `firstSeq == cursor + 1` test exact.
     */
    fun nextSeq(accountId: UUID): Long = jdbc.sql(
        "update accounts set last_seq = last_seq + 1 where id = :accountId returning last_seq",
    )
        .param("accountId", accountId)
        .query(Long::class.java)
        .single()

    /**
     * Appends a snapshot, returning its assigned sequence, or null when this
     * exact change was already stored (an idempotent replay).
     */
    fun appendSnapshot(
        accountId: UUID,
        seq: Long,
        row: NewSnapshot,
    ): Long? = jdbc.sql(
        """
        insert into sync_snapshots
            (seq, account_id, record_id, content_json, deleted,
             client_change_id, kind)
        values (:seq, :accountId, :recordId, :contentJson, false,
                :clientChangeId, :kind)
        on conflict (account_id, client_change_id) do nothing
        returning seq
        """.trimIndent(),
    )
        .param("seq", seq)
        .param("accountId", accountId)
        .param("recordId", row.recordId)
        .param("contentJson", row.contentJson)
        .param("clientChangeId", row.clientChangeId)
        .param("kind", row.kind)
        .query(Long::class.java)
        .optional()
        .orElse(null)

    /** The sequence a replayed change already holds, if it was stored before. */
    fun findSeq(accountId: UUID, clientChangeId: UUID): Long? = jdbc.sql(
        """
        select seq from sync_snapshots
        where account_id = :accountId and client_change_id = :clientChangeId
        """.trimIndent(),
    )
        .param("accountId", accountId)
        .param("clientChangeId", clientChangeId)
        .query(Long::class.java)
        .optional()
        .orElse(null)

    /**
     * Rows an account has accumulated past [afterSeq], less the checkpoints
     * a later checkpoint supersedes.
     *
     * Notably this does *not* filter out the caller's own writes. Echo
     * suppression is the client's job now: it drains `pull` before pushing
     * and then skips its own range, which is cheaper than the server
     * knowing which device wrote what.
     *
     * A superseded checkpoint is left out even when the later one lies past
     * this page: that one is past [afterSeq] too, so the caller reaches it
     * on a later page ([SUPERSEDED]). [limit] counts the rows returned, not
     * the rows stepped over.
     */
    fun after(accountId: UUID, afterSeq: Long, limit: Int): List<Snapshot> = jdbc.sql(
        """
        select $SNAPSHOT_COLUMNS from sync_snapshots s
        where s.account_id = :accountId and s.seq > :afterSeq
          and not $SUPERSEDED
        order by s.seq
        limit :limit
        """.trimIndent(),
    )
        .param("accountId", accountId)
        .param("afterSeq", afterSeq)
        .param("limit", limit)
        .query { rs, _ -> rs.toSnapshot() }
        .list()

    /**
     * The named records as a device rebuilds them, in log order: each one's
     * newest checkpoint, its deltas still stored -- a delta pushed between a
     * writer's pull and its checkpoint sits before the checkpoint -- and a
     * tombstone. Log order because that is the order the rows are applied
     * in, exactly as a pull delivers them.
     */
    fun currentByRecordIds(
        accountId: UUID,
        recordIds: List<String>,
    ): List<Snapshot> {
        if (recordIds.isEmpty()) return emptyList()
        return jdbc.sql(
            """
            select $SNAPSHOT_COLUMNS from sync_snapshots s
            where s.account_id = :accountId
              and s.record_id = any(:recordIds)
              and not $SUPERSEDED
            order by s.seq
            """.trimIndent(),
        )
            .param("accountId", accountId)
            .param("recordIds", recordIds.toTypedArray())
            .query { rs, _ -> rs.toSnapshot() }
            .list()
    }

    /**
     * How many versions this account holds, and what they cost.
     *
     * Reads `content_bytes`, the column Postgres generates from
     * `content_json`, and never `content_json` itself: measuring the
     * envelope here would detoast every row in the account to produce a
     * number already stored beside each one. The single place that
     * measurement is written is the column's own definition, in
     * `V3__snapshot_content_bytes.sql` -- so no statement in Kotlin names
     * it, which is a property the next reader can check by eye.
     *
     * **Counted over `content_bytes` rather than over rows.** The column is
     * null exactly where `content_json` is, so `count` and `sum` describe
     * the same set and a tombstone -- which is a fact about a record, not a
     * version of it -- adds to neither. A record left holding only a
     * tombstone therefore reads as zero and zero.
     *
     * `sum` over no rows is null, not zero, so a fresh account would
     * otherwise answer with an absent figure rather than an empty one.
     */
    fun storageFigures(accountId: UUID): StorageFigures = jdbc.sql(
        """
        select count(content_bytes) as count,
               coalesce(sum(content_bytes), 0) as bytes
        from sync_snapshots
        where account_id = :accountId
        """.trimIndent(),
    )
        .param("accountId", accountId)
        .query { rs, _ -> rs.toStorageFigures() }
        .single()

    /**
     * The same figures per record, for the records the caller named.
     *
     * Grouped rather than looped: the ids come from one request and the
     * answer is one statement over the index that already serves
     * fetch-by-id.
     *
     * A named record the account holds no row for is absent from the map
     * rather than present as zero -- there is no group without a row. That
     * is the same set [currentByRecordIds] answers over, so a caller can put
     * the two side by side without reconciling their keys.
     */
    fun storageFiguresByRecordId(
        accountId: UUID,
        recordIds: List<String>,
    ): Map<String, StorageFigures> {
        if (recordIds.isEmpty()) return emptyMap()
        return jdbc.sql(
            """
            select record_id,
                   count(content_bytes) as count,
                   coalesce(sum(content_bytes), 0) as bytes
            from sync_snapshots
            where account_id = :accountId and record_id = any(:recordIds)
            group by record_id
            """.trimIndent(),
        )
            .param("accountId", accountId)
            .param("recordIds", recordIds.toTypedArray())
            .query { rs, _ ->
                rs.getString("record_id") to rs.toStorageFigures()
            }
            .list()
            .toMap()
    }

    /** The highest sequence allocated to this account, 0 if none. */
    fun maxSeq(accountId: UUID): Long = jdbc.sql(
        "select last_seq from accounts where id = :accountId",
    )
        .param("accountId", accountId)
        .query(Long::class.java)
        .single()

    /**
     * The sequence of [recordId]'s newest stored checkpoint, or null when it
     * has none.
     */
    fun newestCheckpointSeq(accountId: UUID, recordId: String): Long? =
        jdbc.sql(
            """
            select seq from sync_snapshots
            where account_id = :accountId and record_id = :recordId
              and kind = 'checkpoint'
            order by seq desc
            limit 1
            """.trimIndent(),
        )
            .param("accountId", accountId)
            .param("recordId", recordId)
            .query(Long::class.java)
            .optional()
            .orElse(null)

    /**
     * Which of [recordIds] the account holds a tombstone for.
     *
     * Reads `record_id` and `deleted` and nothing else: that a record was
     * deleted is a fact the log already holds in plaintext, and the push
     * that asks is never looked into
     * (`doc/adr/0001-server-never-reads-note-content.md`).
     */
    fun tombstonedRecordIds(
        accountId: UUID,
        recordIds: Collection<String>,
    ): Set<String> {
        if (recordIds.isEmpty()) return emptySet()
        return jdbc.sql(
            """
            select record_id from sync_snapshots
            where account_id = :accountId and record_id = any(:recordIds)
              and deleted = true
            """.trimIndent(),
        )
            .param("accountId", accountId)
            .param("recordIds", recordIds.toTypedArray())
            .query { rs, _ -> rs.getString("record_id") }
            .set()
    }

    /**
     * Deletes [recordId]'s deltas at or below [pulledThroughSeq] and all but
     * its [checkpointsKept] newest checkpoints; the caller holds the account
     * lock and has just stored a checkpoint whose writer had pulled through
     * [pulledThroughSeq].
     *
     * The one deletion ordinary work performs. A delta at or below the
     * position was in the log when the writer pulled, so the checkpoint
     * holds it. A delta above it -- pushed between that pull and the
     * checkpoint -- is not in the checkpoint and is never touched here.
     * Tombstones are neither kind and stay.
     *
     * [checkpointsKept] is one when the stored checkpoint said it cuts its
     * record's history, and the deployment's depth otherwise; deleting the
     * older checkpoints is the same statement either way.
     */
    fun compact(
        accountId: UUID,
        recordId: String,
        pulledThroughSeq: Long,
        checkpointsKept: Int,
    ): Int = jdbc.sql(
        """
        delete from sync_snapshots
        where account_id = :accountId and record_id = :recordId
          and (
              (kind = 'delta' and seq <= :pulledThroughSeq)
              or (kind = 'checkpoint' and seq not in (
                  select seq from sync_snapshots
                  where account_id = :accountId and record_id = :recordId
                    and kind = 'checkpoint'
                  order by seq desc
                  limit :checkpointsKept
              ))
          )
        """.trimIndent(),
    )
        .param("accountId", accountId)
        .param("recordId", recordId)
        .param("pulledThroughSeq", pulledThroughSeq)
        .param("checkpointsKept", checkpointsKept)
        .update()

    /**
     * Whether [recordId] holds a live row -- one that is not its tombstone --
     * above [seq]: a change a device that applied the record through [seq]
     * never saw.
     *
     * Reads `seq` and `deleted` and nothing else
     * (`doc/adr/0001-server-never-reads-note-content.md`).
     */
    fun holdsLiveRowAbove(
        accountId: UUID,
        recordId: String,
        seq: Long,
    ): Boolean =
        jdbc.sql(
            """
            select exists (
                select 1 from sync_snapshots
                where account_id = :accountId and record_id = :recordId
                  and deleted = false and seq > :seq
            )
            """.trimIndent(),
        )
            .param("accountId", accountId)
            .param("recordId", recordId)
            .param("seq", seq)
            .query(Boolean::class.java)
            .single()

    /**
     * Drops a note's content versions, leaving any existing tombstone alone.
     *
     * Excluding tombstones is what makes purging idempotent: a repeated
     * purge finds nothing to remove and so does not announce a second
     * deletion or consume a sequence.
     */
    fun deleteRecordVersions(accountId: UUID, recordId: String): Int = jdbc.sql(
        """
        delete from sync_snapshots
        where account_id = :accountId and record_id = :recordId and deleted = false
        """.trimIndent(),
    )
        .param("accountId", accountId)
        .param("recordId", recordId)
        .update()

    /**
     * Records that a note is gone, so siblings can drop their local copy.
     *
     * The tombstone carries no content and no timestamp -- the fact and the
     * note id are the whole payload. Any earlier tombstone for the same note
     * is replaced, so a note that was resurrected and purged again still
     * leaves exactly one. It is itself removed once every active device has
     * pulled past it.
     */
    fun replaceTombstone(accountId: UUID, seq: Long, recordId: String) {
        jdbc.sql(
            """
            delete from sync_snapshots
            where account_id = :accountId and record_id = :recordId and deleted = true
            """.trimIndent(),
        )
            .param("accountId", accountId)
            .param("recordId", recordId)
            .update()

        jdbc.sql(
            """
            insert into sync_snapshots
                (seq, account_id, record_id, content_json, deleted, client_change_id)
            values (:seq, :accountId, :recordId, null, true, gen_random_uuid())
            """.trimIndent(),
        )
            .param("seq", seq)
            .param("accountId", accountId)
            .param("recordId", recordId)
            .update()
    }

    /**
     * Drops the listed versions, never a note's newest one.
     *
     * That exclusion is the safety rail: which versions to drop is decided
     * by client-side logic, and without it a buggy client could delete a
     * live note's only remaining content. Expressed as a correlated
     * group-by so the rail holds even for a partially-valid request.
     */
    fun purge(accountId: UUID, seqs: List<Long>): Int = jdbc.sql(
        """
        delete from sync_snapshots
        where account_id = :accountId
          and seq = any(:seqs)
          and seq not in (
              select max(seq) from sync_snapshots
              where account_id = :accountId group by record_id
          )
        """.trimIndent(),
    )
        .param("accountId", accountId)
        .param("seqs", seqs.toTypedArray())
        .update()

    /**
     * A page of accounts holding at least one tombstone, in account order.
     *
     * The candidate set for collection, taken from the log itself: an account
     * with no tombstone has nothing to collect, however many devices it has.
     * That is why nothing here enumerates accounts -- the question "which
     * accounts might have work" is one this table can answer on its own.
     *
     * Keyset rather than offset, so a pass that collects as it goes still
     * sees every account exactly once.
     */
    fun accountsWithTombstonesAfter(afterAccountId: UUID?, limit: Int): List<UUID> {
        val filter = if (afterAccountId == null) "" else "and account_id > :after "
        val spec = jdbc.sql(
            """
            select distinct account_id from sync_snapshots
            where deleted = true $filter
            order by account_id
            limit :limit
            """.trimIndent(),
        ).param("limit", limit)
        afterAccountId?.let { spec.param("after", it) }
        return spec.query { rs, _ -> rs.getObject("account_id", UUID::class.java) }.list()
    }

    /**
     * Drops tombstones every device has already seen.
     *
     * [minPulledSeq] is the lowest cursor across the account's devices; a
     * tombstone at or below it has been delivered everywhere and has no
     * remaining job. Devices that stop reporting are signed out rather than
     * allowed to pin tombstones indefinitely.
     */
    fun purgeDeliveredTombstones(accountId: UUID, minPulledSeq: Long): Int = jdbc.sql(
        """
        delete from sync_snapshots
        where account_id = :accountId and deleted = true and seq <= :minPulledSeq
        """.trimIndent(),
    )
        .param("accountId", accountId)
        .param("minPulledSeq", minPulledSeq)
        .update()
}

/**
 * The two aggregates answer the same pair of numbers and read it the same
 * way, so the column aliases above are a contract between them rather than
 * decoration.
 */
private fun ResultSet.toStorageFigures() = StorageFigures(
    count = getLong("count"),
    bytes = getLong("bytes"),
)

private fun ResultSet.toSnapshot() = Snapshot(
    seq = getLong("seq"),
    recordId = getString("record_id"),
    contentJson = getString("content_json"),
    deleted = getBoolean("deleted"),
    clientChangeId = getObject("client_change_id", UUID::class.java),
    kind = getString("kind"),
)
