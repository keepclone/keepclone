# Deployment: two images, two origins

A self-hosted install is one `docker compose up --build` at the repository
root and two published ports: the app on `:9090` and the API on `:8080`.
Two images, because the server never learns what a browser's files are
([ADR-0037](../adr/0037-web-is-a-supported-target.md) r4) — and because a
backend developer should not have to build a Flutter SDK to rebuild the
server.

```text
CD  what one `docker compose up` brings up

  docker-compose.yml (root, name: keepclone)
    ├── db       postgres:17-alpine          (volume keepclone-db)
    ├── backend  context backend/  ── ${BACKEND_PORT:-8080}:8080
    │              KEEPCLONE_WEB_URL ─▶ the one origin CORS allows
    └── web      context frontend/ ── ${WEB_PORT:-9090}:80
                   KEEPCLONE_BACKEND_URL ─▶ /config.json ─▶ server field
```

The trust boundary does not move: the operator who holds the ciphertext is
the operator who ships the code, whether that is one image or two
([`doc/security.md`](../security.md)).

## The two variables, and why there are two

| Variable | Read by | What it is |
|---|---|---|
| `KEEPCLONE_BACKEND_URL` | the **web** image, at start-up | Written into `config.json` beside the app; the client reads it once and prefills its server field |
| `KEEPCLONE_WEB_URL` | the **backend**, as `keepclone.web.url` | The one origin its CORS policy allows. No wildcard |

Both are addresses **a browser** uses, not addresses inside the Docker
network: `http://backend:8080` is reachable from the web container and from
nothing a user holds. They default to `localhost` on the two published
ports, which is right for the machine running the stack and wrong for
everything else — a phone, another machine on the LAN, a reverse proxy.
`.env.example` at the repository root is where an operator sets them.

Neither is compiled in. A `--dart-define` at build time would put one
deployment's address inside the image and stop a self-hoster using the
published one.

`config.json` is rendered by a script the nginx image runs before it
starts, from whatever the variable held; with the variable unset the file
is still written, carrying an empty string. A client that cannot read it
starts with an empty field, which is what a device build does anyway — the
address is typed in, and the session keeps what was used.

## Which side sets which header

Everything about *serving* the app is nginx's, in
[`frontend/nginx.conf`](../../frontend/nginx.conf):

- `Cross-Origin-Opener-Policy: same-origin` and
  `Cross-Origin-Embedder-Policy: require-corp`. That pair is what makes the
  page cross-origin isolated, and cross-origin isolation is what lets drift
  open the **origin private file system** instead of falling back to
  IndexedDB (ADR-0037 r3; the client's half is
  [`frontend/doc/architecture/persistence.md`](../../frontend/doc/architecture/persistence.md)).
  Who serves the page therefore decides where the database lives.
- `Cache-Control: no-cache`, with the `Last-Modified` nginx sends anyway.
  Nothing `flutter build web` emits carries a content hash in its name —
  `main.dart.js` is `main.dart.js` in every build there will ever be — so a
  long-lived cache would strand an open tab on old code. `no-cache` is not
  `no-store`: storing is what makes the 304 possible, and `no-store` would
  re-download the 4.5 MB client on every reload.

Everything about *calling* the API is the backend's, in
`config/SecurityConfig.kt`: one CORS policy, allowing `keepclone.web.url`
and the four methods and three headers the client actually sends, with no
credentials, since the token is one the client holds rather than a cookie a
foreign page could ride.

The build flag `--no-web-resources-cdn` belongs to the same story: without
it the page fetches CanvasKit from `gstatic.com`, which a private network
with no route out cannot reach and `require-corp` would refuse in any case.

## Cross-origin isolation does not refuse the API call

```yaml
trap:
  binds:
    - frontend/nginx.conf
    - backend/src/main/kotlin/com/keepclone/backend/config/SecurityConfig.kt
```

`require-corp` makes every **subresource** the page loads prove it may be
embedded — an image, a script, a font from somewhere else needs
`Cross-Origin-Resource-Policy` or it does not load. It reads as "this page
may not touch another origin", and that is the wrong reading: an explicit
`fetch` in CORS mode is not a no-cors subresource, so what governs a call
to the API is the CORS policy alone.

The pair that has to line up is therefore isolation on one side and CORS on
the other, and each is set in a different image. A page that is isolated
but calling an origin the backend does not allow fails in the network
panel with no CORS header on the response, not with a COEP complaint —
which is the message to read the right way round the first time.

## Both proxy layouts work

The two variables are all a reverse proxy needs, and there is no
third layout baked into either image: nginx here serves files and proxies
nothing.

**Two subdomains.** `notes.example.com` to the web port,
`api.example.com` to the backend port; set `KEEPCLONE_WEB_URL` and
`KEEPCLONE_BACKEND_URL` to exactly those. The origins differ, so every
call preflights and the backend's policy is what allows it.

**One domain, one prefix.** `example.com/` to the web port and
`example.com/api/` to the backend port, the proxy stripping `/api` before
forwarding. Then `KEEPCLONE_BACKEND_URL=https://example.com/api` and
`KEEPCLONE_WEB_URL` can be left out entirely: same origin, so nothing ever
preflights. What this needs from the client is that a server URL's base
path survives — `ApiClient` joins its paths onto it rather than resolving
against it, because `Uri.resolve` of an absolute path replaces the base's
path and would turn `https://example.com/api` into
`https://example.com/sync/push`.

There is no SPA fallback in the nginx config. There is no router
([ADR-0009](../adr/0009-no-router-until-needed.md)), so a path the build
does not carry is a 404; rewriting one to `index.html` is what to add when
a router justifies it.

## Running one beside the shared stack

The compose project is machine-wide, so `docker compose up --build` from
the root replaces the stack every other checkout is using. A stack of your
own is a project name and two ports:

```sh
WEB_PORT=9091 BACKEND_PORT=8091 docker compose -p keepclone-mine up --build -d
cd backend && python3 tool/smoke_test.py \
    --base-url http://localhost:8091 --web-url http://localhost:9091
docker compose -p keepclone-mine down -v
```

The first build of the web image clones a Flutter SDK and takes minutes.
That layer is keyed on `frontend/.fvmrc` alone, so a client edit rebuilds
only what is below it.
