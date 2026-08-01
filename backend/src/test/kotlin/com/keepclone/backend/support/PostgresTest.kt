package com.keepclone.backend.support

import org.springframework.boot.test.context.TestConfiguration
import org.springframework.boot.testcontainers.service.connection.ServiceConnection
import org.springframework.context.annotation.Bean
import org.testcontainers.postgresql.PostgreSQLContainer

/**
 * Tests run against real Postgres rather than an in-memory substitute.
 *
 * The parts most worth testing -- `on conflict do nothing returning`, a shared
 * sequence, advisory locks -- are Postgres behaviour, so a stand-in would test
 * something the production database does not do. Requires a running Docker
 * daemon.
 */
@TestConfiguration(proxyBeanMethods = false)
class PostgresTest {

    @Bean
    @ServiceConnection
    fun postgres(): PostgreSQLContainer =
        PostgreSQLContainer("postgres:17-alpine").withReuse(true)
}
