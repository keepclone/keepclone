package com.keepclone.backend.sync

import org.springframework.jdbc.core.simple.JdbcClient
import org.springframework.stereotype.Repository
import java.time.Instant
import java.time.OffsetDateTime
import java.time.ZoneOffset
import java.util.UUID

/**
 * The `sync_device_cursors` table: how far each device has pulled.
 *
 * Plain SQL alongside [SnapshotsRepository] rather than JPA, for the same
 * reasons: seeding needs `insert ... on conflict do nothing`, advancing needs
 * a `greatest(...)` upsert, and the sweep is a keyset scan. Nothing here is
 * ever navigated as an object graph.
 *
 * Every statement below is a single statement, which is what lets the
 * maintenance passes run batch by batch without holding one long transaction
 * open across the whole sweep.
 */
@Repository
class DeviceCursorsRepository(private val jdbc: JdbcClient) {

    /**
     * Records where a pull left this device, creating its row if the device
     * has never pulled before.
     *
     * `greatest` rather than a plain assignment: a cursor may only move
     * forward, and two pulls racing must not let the slower one walk it back
     * over a change the client already applied.
     */
    fun recordPullPosition(deviceRowId: UUID, accountId: UUID, cursor: Long) {
        jdbc.sql(
            """
            insert into sync_device_cursors (device_id, account_id, last_pulled_seq)
            values (:deviceId, :accountId, :cursor)
            on conflict (device_id) do update
                set last_pulled_seq =
                    greatest(sync_device_cursors.last_pulled_seq, excluded.last_pulled_seq)
            """.trimIndent(),
        )
            .param("deviceId", deviceRowId)
            .param("accountId", accountId)
            .param("cursor", cursor)
            .update()
    }

    /**
     * Gives a device that has never pulled a cursor at 0, so it pins
     * tombstones the way an active device does.
     *
     * Idempotent by construction, which is what makes the maintenance pass
     * free to re-ask over an overlapping window.
     *
     * @return 1 if a row was created, 0 if the device already had one.
     */
    fun seed(deviceRowId: UUID, accountId: UUID): Int = jdbc.sql(
        """
        insert into sync_device_cursors (device_id, account_id, last_pulled_seq)
        values (:deviceId, :accountId, 0)
        on conflict (device_id) do nothing
        """.trimIndent(),
    )
        .param("deviceId", deviceRowId)
        .param("accountId", accountId)
        .update()

    /**
     * The furthest a tombstone on this account may be dropped from, or null
     * when no device on it holds a cursor.
     *
     * Written as an ordered `limit 1` rather than `min(...)` so "no devices"
     * comes back as an empty result rather than as a row containing null --
     * the two mean different things here, and only one of them permits
     * collection.
     */
    fun lowestCursor(accountId: UUID): Long? = jdbc.sql(
        """
        select last_pulled_seq from sync_device_cursors
        where account_id = :accountId
        order by last_pulled_seq
        limit 1
        """.trimIndent(),
    )
        .param("accountId", accountId)
        .query(Long::class.java)
        .optional()
        .orElse(null)

    /**
     * A page of device ids this table holds, in id order.
     *
     * Keyset rather than offset so the sweep stays correct while it deletes
     * from under itself: each page asks for ids above the last one seen.
     */
    fun deviceIdsAfter(afterDeviceRowId: UUID?, limit: Int): List<UUID> {
        val filter = if (afterDeviceRowId == null) "" else "where device_id > :after "
        val spec = jdbc.sql(
            "select device_id from sync_device_cursors ${filter}order by device_id limit :limit",
        ).param("limit", limit)
        afterDeviceRowId?.let { spec.param("after", it) }
        return spec.query { rs, _ -> rs.getObject("device_id", UUID::class.java) }.list()
    }

    /** Drops the cursors of devices auth no longer has. */
    fun forget(deviceRowIds: Collection<UUID>): Int {
        if (deviceRowIds.isEmpty()) return 0
        return jdbc.sql("delete from sync_device_cursors where device_id in (:deviceIds)")
            .param("deviceIds", deviceRowIds)
            .update()
    }

    /**
     * When the maintenance pass last looked for newly enrolled devices.
     *
     * Read back through [OffsetDateTime] rather than asking the driver for an
     * `Instant` directly, which pgjdbc does not offer for `timestamptz`.
     */
    fun devicesSweptThrough(): Instant = jdbc.sql(
        "select devices_swept_through from sync_maintenance",
    )
        .query { rs, _ -> rs.getObject("devices_swept_through", OffsetDateTime::class.java) }
        .single()
        .toInstant()

    fun recordDevicesSweptThrough(sweptThrough: Instant) {
        jdbc.sql("update sync_maintenance set devices_swept_through = :sweptThrough")
            .param("sweptThrough", sweptThrough.atOffset(ZoneOffset.UTC))
            .update()
    }
}
