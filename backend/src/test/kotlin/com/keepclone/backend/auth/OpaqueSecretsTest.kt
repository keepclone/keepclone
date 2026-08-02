package com.keepclone.backend.auth

import org.assertj.core.api.Assertions.assertThat
import org.junit.jupiter.api.Test

class OpaqueSecretsTest {

    private val secrets = OpaqueSecrets()

    @Test
    fun `generated tokens are unique and url-safe`() {
        val tokens = List(100) { secrets.newDeviceToken() }

        assertThat(tokens.toSet()).hasSize(100)
        assertThat(tokens).allMatch { it.matches(Regex("[A-Za-z0-9_-]+")) }
    }

    @Test
    fun `api keys are tagged so a leaked one can be recognised`() {
        val keys = List(100) { secrets.newApiKey() }

        assertThat(keys.toSet()).hasSize(100)
        assertThat(keys).allMatch { it.matches(Regex("kc_[A-Za-z0-9_-]+")) }
    }

    @Test
    fun `hashing is stable and does not reveal the secret`() {
        val token = secrets.newDeviceToken()

        val hash = secrets.hash(token)

        assertThat(hash).isEqualTo(secrets.hash(token))
        assertThat(hash).hasSize(64).doesNotContain(token)
    }

    @Test
    fun `different secrets hash differently`() {
        assertThat(secrets.hash("a")).isNotEqualTo(secrets.hash("b"))
    }
}
