package com.keepclone.backend.server

/**
 * Everything a browser may fetch from this server before it has a token:
 * the web client itself, served at the root
 * (`doc/adr/0037-web-is-a-supported-target.md` r4).
 *
 * **One list, read twice.** A page load has to pass two rails that both
 * refuse by default -- [ApiVersionFilter], because a browser fetching a
 * script declares no `Keepclone-Api-Version`, and the security chain,
 * whose last rule is `anyRequest().authenticated()`. Two copies of "what
 * the browser may fetch anonymously" would be two things to keep in step,
 * so both read this.
 *
 * **It is a positive list, and that is the point.** Inverting it into
 * "every GET outside the API prefixes is public" would never break when
 * Flutter renames an output file, and would silently make the next
 * endpoint added outside those prefixes anonymous. This fails the other
 * way: a file left out is 401 and the app does not start, which the
 * browser check finds at once. A Flutter upgrade that renames an output
 * is what to remember that for
 * (`backend/doc/architecture/web-client.md`).
 *
 * The names are what `flutter build web --no-web-resources-cdn` emits.
 */
object WebClientPaths {

    /**
     * The files at the root of the build, plus `/` itself, which Boot's
     * welcome-page mapping answers by forwarding to `index.html`.
     */
    private val files = listOf(
        "/",
        "/index.html",
        "/flutter_bootstrap.js",
        "/flutter.js",
        "/main.dart.js",
        "/flutter_service_worker.js",
        "/version.json",
        "/manifest.json",
        "/favicon.png",
        // drift's worker and the SQLite build it loads: the client's
        // database, in the origin (`doc/adr/0037-...` r3).
        "/drift_worker.js",
        "/sqlite3.wasm",
    )

    /** Directories the build fills, served whole. */
    private val directories = listOf("/assets/", "/canvaskit/", "/icons/")

    /**
     * The same surface as matcher patterns, for the security chain.
     *
     * A directory gets a wildcard suffix; a file stays itself. Spelling
     * such a pattern out here would open a nested comment -- Kotlin's
     * block comments nest, so the first close would end the wrong one.
     */
    val patterns: Array<String> =
        (files + directories.map { "$it**" }).toTypedArray()

    /**
     * Whether [path] is part of the client, for a caller matching a
     * request URI by hand rather than through a matcher.
     */
    fun covers(path: String): Boolean =
        path in files || directories.any { path.startsWith(it) }
}
