package com.keepclone.backend.config

import org.springframework.boot.context.properties.ConfigurationProperties

/**
 * The one browser origin this deployment answers cross-origin calls from.
 *
 * The app and the API are two images on two ports
 * (`doc/architecture/deployment.md`), so a browser calling this server is
 * calling a different origin than the one that served the page, and the
 * call only happens if this names that origin. One value and no wildcard:
 * which origin a deployment trusts is the operator's to say, and
 * `Access-Control-Allow-Origin: *` would say every one of them.
 *
 * Unset means no cross-origin browser is allowed, and that is a working
 * deployment rather than a broken one: behind a single domain with a path
 * prefix the page and the API share an origin, so nothing ever preflights.
 */
@ConfigurationProperties(prefix = "keepclone.web")
data class WebOriginProperties(
    /**
     * The scheme, host and port the app is served from --
     * `https://notes.example.com`, no trailing slash, since that is the
     * spelling a browser puts in `Origin`.
     */
    val url: String? = null,
)
