package com.keepclone.backend

import com.keepclone.backend.support.PostgresTest
import org.junit.jupiter.api.Test
import org.springframework.boot.test.context.SpringBootTest
import org.springframework.context.annotation.Import

@SpringBootTest
@Import(PostgresTest::class)
class BackendApplicationTests {

    /** Also proves the Flyway migration applies and Hibernate validates against it. */
    @Test
    fun contextLoads() {
    }
}
