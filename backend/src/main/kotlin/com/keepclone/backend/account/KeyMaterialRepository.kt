package com.keepclone.backend.account

import org.springframework.data.jpa.repository.JpaRepository
import java.util.UUID

/**
 * Keyed by account id, so there is no lookup that is not already scoped to one
 * account -- the isolation is the primary key rather than a filter a query
 * could omit.
 */
interface KeyMaterialRepository : JpaRepository<KeyMaterial, UUID>
