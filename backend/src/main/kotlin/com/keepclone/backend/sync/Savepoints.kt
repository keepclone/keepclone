package com.keepclone.backend.sync

import org.springframework.jdbc.datasource.DataSourceUtils
import org.springframework.stereotype.Component
import org.springframework.transaction.annotation.Propagation
import org.springframework.transaction.annotation.Transactional
import javax.sql.DataSource

/**
 * Runs work inside the caller's transaction and undoes it, keeping only
 * what the work returned.
 *
 * A JDBC savepoint on the connection the transaction is bound to, rather
 * than `PROPAGATION_NESTED`: the JPA transaction manager refuses nested
 * transactions unless `nestedTransactionAllowed` is switched on for the
 * whole application, and one measurement in push is no reason to change
 * what every other `@Transactional` may do.
 */
@Component
class Savepoints(private val dataSource: DataSource) {

    /** Runs [work], rolls back everything it wrote, and returns its value. */
    @Transactional(propagation = Propagation.MANDATORY)
    fun <T> undone(work: () -> T): T {
        val connection = DataSourceUtils.getConnection(dataSource)
        val savepoint = connection.setSavepoint()
        try {
            return work()
        } finally {
            connection.rollback(savepoint)
            connection.releaseSavepoint(savepoint)
        }
    }
}
