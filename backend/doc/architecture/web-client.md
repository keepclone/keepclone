# The web client, served from here

A self-hosted install is one URL: this server answers the API *and* hands a
browser the Flutter client at its root
([ADR-0037](../../../doc/adr/0037-web-is-a-supported-target.md) r4). The
API is then same-origin, which is why there is no CORS policy anywhere in
this codebase, and the trust boundary does not move — the host that holds
the ciphertext is the host that serves the code
([`doc/security.md`](../../../doc/security.md)).

## What is served, and where it comes from

`spring.web.resources.static-locations` points at `file:/app/web/`, which
the image fills: `backend/Dockerfile` builds the client in a stage of its
own and copies `build/web` there. The stage clones the SDK at the version
`frontend/.fvmrc` names, so the image and a developer's checkout compile
the client with one Flutter
([ADR-0010](../../../doc/adr/0010-toolchains-pinned-in-repo.md)) — `fvm`
itself cannot be used for it, being a Dart program in an image that has no
Dart until the SDK is fetched.

The build is `flutter build web --no-web-resources-cdn`. Without the flag
the page fetches CanvasKit from `gstatic.com`, and this deployment must
start on a private network with no route out at all; the isolation headers
below would refuse it in any case.

**A server started any other way serves no client.** `bootRun` has no
`/app/web`, so the resource handler resolves nothing and Boot registers no
welcome page — the API is exactly what it was, which is what keeps the
backend-only loop unchanged. The same is true of every test except
`WebClientApiTest`, which points the static locations at a directory of
stand-ins.

## Two rails, one list

A page load has to pass two things that both refuse by default, and
neither knows about the other:

```text
SD  a browser asking for the app
GET /                  ApiVersionFilter  no Keepclone-Api-Version
                       -> exempt: WebClientPaths.covers("/")
                       SecurityConfig    anyRequest().authenticated()
                       -> permitted: WebClientPaths.patterns
                       WelcomePageHandlerMapping -> forward:index.html
```

`WebClientPaths` is the one list both read — the filter by prefix, the
chain by matcher pattern. Two copies of "what a browser may fetch without a
token" is the drift this repository keeps registries to prevent.

It is a **positive** list. The alternative — every GET outside the API
prefixes is public — never breaks, and silently makes the next endpoint
added outside those prefixes anonymous. This one fails the other way.

## A file this list does not name is a 401, and the app does not start

```yaml
trap:
  binds:
    - backend/src/main/kotlin/com/keepclone/backend/server/WebClientPaths.kt
    - backend/Dockerfile
```

The names in the list are what `flutter build web` emits today:
`index.html`, `flutter_bootstrap.js`, `flutter.js`, `main.dart.js`, the
service worker, `version.json`, `manifest.json`, `favicon.png`, drift's
worker and `sqlite3.wasm`, plus `assets/`, `canvaskit/` and `icons/`. A
Flutter upgrade that renames or adds an output is the case to remember
this for: nothing in `./gradlew test` or `fvm flutter test` can see it,
because neither runs a real build against a real server. The symptom is a
401 in the browser's network panel and a page that does not start, and
`tool/smoke_test.py` against a built stack is the check that finds it.

## Nothing rewrites an unknown path

There is no router and no deep link
([ADR-0009](../../../doc/adr/0009-no-router-until-needed.md)), so a path
the build does not carry is refused rather than answered with
`index.html`. Which refusal it gets depends on who asked: a browser
declares no API version, so the floor answers first with **426**, while a
client that declares one falls past the positive list to **401**. Both are
"not the app", which is the only property being kept here. An SPA fallback
is what to add when there is a router to justify it, and not before.

## What the cache headers have to do

Nothing `flutter build web` emits carries a content hash in its name —
`main.dart.js` is `main.dart.js` in every build there will ever be. A
long-lived `Cache-Control` would therefore strand an open tab on old code
after a redeploy, with no way to tell it apart from the new one. So the
files are served `no-cache` with `Last-Modified`: the browser revalidates
and gets a 304 for the 4.5 MB it already has, and a plain reload after a
redeploy picks the new build up.

`no-cache` is not `no-store`. Storing is what makes the 304 possible;
`no-store` would re-download the whole client on every reload.

## Spring Security writes a `Cache-Control` only where the response has none

```yaml
trap:
  binds:
    - backend/src/main/kotlin/com/keepclone/backend/config/**
    - backend/src/main/resources/application.yml
```

Its default is `no-cache, no-store, max-age=0, must-revalidate`, which
would defeat the paragraph above — and reading the configuration is not
enough to know which one won, since the header writer runs on the way out
and steps aside only when the resource handler has already set one. Read
the header off the wire (`curl -sI`, or the smoke test's check) rather
than off `application.yml`.

## Cross-origin isolation is what decides the client's storage

The chain sets `Cross-Origin-Opener-Policy: same-origin` and
`Cross-Origin-Embedder-Policy: require-corp` on every response. That pair
is what makes the page cross-origin isolated, and cross-origin isolation
is what lets drift open the **origin private file system** instead of
falling back to IndexedDB (ADR-0037 r3 — the client's half is
[`frontend/doc/architecture/persistence.md`](../../../frontend/doc/architecture/persistence.md)).
Who serves the page therefore decides where the database lives, which is
not obvious from either side alone.

The cost is that every subresource must be same-origin or carry a CORP
header of its own. Everything this page loads is same-origin once
CanvasKit is local, so isolation costs the app nothing — but it is the
reason the CDN flag above is not optional. The headers land on API
responses too, where they mean nothing and cost nothing; scoping them to
the client's files would be a second filter for no gain.
