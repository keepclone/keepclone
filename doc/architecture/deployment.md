# Deployment: the API, and the origin a browser's client is served from

A self-hosted install is one `docker compose up --build` at the repository
root: Postgres and the backend, the API published on `:8080`. The app is
the Android shell in `mobile/`, which is installed on the phone and
reaches the API from there, so the stack serves no client. The browser's
client is `F099`'s: until it is built, nothing listens on `:9090`, and
`WEB_PORT` stays only because the backend's one allowed origin defaults
from it.

```text
CD  what one `docker compose up` brings up

  docker-compose.yml (root, name: keepclone)
    ├── db       postgres:17-alpine          (volume keepclone-db)
    └── backend  context backend/  ── ${BACKEND_PORT:-8080}:8080
                   KEEPCLONE_WEB_URL ─▶ the one origin CORS allows,
                     by default http://localhost:${WEB_PORT:-9090}
```

The page a browser loads and the API it calls are two origins, and that
holds once the browser's client has an image of its own beside the
backend's, since the server never learns what a browser's files are
([ADR-0038](../adr/0038-one-rust-core-and-a-shell-per-platform.md),
keeping what [ADR-0037](../adr/0037-web-is-a-supported-target.md) r4
settled). The trust boundary does not move: the operator who holds the
ciphertext is the operator who ships the code, whether that is one image
or two ([`doc/security.md`](../security.md)).

## What the app accepts, and the way to https:// at home

```yaml
https:// address:  joins with nothing asked
http:// address:   joins only once the person ticks a box beside a
                   warning that someone on the network could delete
                   every note on every device, for good (ADR-0044).
                   Any host, a LAN address included
a bare name:       notes.example.com or nas.lan:8080, with no scheme,
                   is completed to https:// and shown in the field
                   before it is asked. Against the stack as it comes,
                   which is plain http://, that fails, and the message
                   suggests http://; typing it brings the warning and
                   the box above
a redirect:        followed by no request, so a proxy that sends
                   http:// on to https:// answers the connection test
                   as no keepclone server; give the phone the https://
                   address itself
```

The stack as it comes is plain `http://` on `:8080`. Over `http://`
anyone on the network can read the API key when a device joins and a
device's token every time it syncs, and with either delete every note,
sign every device out and stop the recovery code from joining a new
device. They cannot read a note unless they guess a weak passphrase
(`doc/security.md`, "Over plain http://, the network is an
adversary"). So `http://` is for a network that is itself private:
WireGuard or Tailscale, or a home network only you control. Not the
internet, and not café, office or hotel Wi-Fi.

Two ways to `https://` at home, each behind a reverse proxy that
terminates TLS in front of the backend's port:

- **A certificate authority of your own.** Make a CA, sign the
  server's certificate with it for the name or address the phone uses,
  and install the CA on the phone once, in Android's user trust store
  (on stock Android: Settings, Security, Encryption and credentials,
  Install a certificate, CA certificate; the path differs by maker).
  The core trusts that store
  ([ADR-0042](../adr/0042-the-phones-tls-is-rustls-on-ring.md),
  "What a person can connect to"). A self-signed server certificate
  with no CA, or one the phone has not been told about, fails the
  handshake, and the app has no "trust it anyway".
- **Let's Encrypt with a DNS challenge**, for a name under a domain you
  own. The challenge is a TXT record at your DNS provider, so the
  server never has to be reachable from the internet, and the name may
  resolve to a private address, or only on your own DNS.

## The variable, and what it names

| Variable | Read by | What it is |
|---|---|---|
| `KEEPCLONE_WEB_URL` | the **backend**, as `keepclone.web.url` | The one origin its CORS policy allows. No wildcard |

It is an address **a browser** uses, not one inside the Docker network.
It defaults to `localhost` on `WEB_PORT`, which is right for the machine
running the stack and wrong for everything else — another machine on the
LAN, a reverse proxy. `.env.example` at the repository root is where an
operator sets it. A phone never sends an `Origin`, so the Android shell
is not governed by it at all.

## Which side sets which header

Everything about *serving* the browser's client belongs to the image that
serves it, which `F099` builds. What that image owes the core is one
pair, and the pair is decided here rather than there:

- `Cross-Origin-Opener-Policy: same-origin` and
  `Cross-Origin-Embedder-Policy: require-corp`. That pair is what makes the
  page cross-origin isolated. The core runs in a Web Worker over the origin
  private file system, whose synchronous access handles are what its
  SQLite opens (ADR-0038 r5;
  [`core/doc/architecture/storage.md`](../../core/doc/architecture/storage.md)),
  and the passphrase unlock runs in that worker so it never blocks the
  page. Who serves the page therefore decides whether the core can open
  its database at all.

`core/bindings/wasm/check/check.mjs` sends the same two headers when it
serves the core to a headless browser; the constants there and the list
above are the one pair.

Everything about *calling* the API is the backend's, in
`config/SecurityConfig.kt`: one CORS policy, allowing `keepclone.web.url`
and the four methods and three headers a client actually sends, with no
credentials, since the token is one the client holds rather than a cookie a
foreign page could ride. `backend/tool/smoke_test.py` checks that answer
against `--web-url`, which needs nothing served on that origin.

## Cross-origin isolation does not refuse the API call

```yaml
trap:
  binds:
    - core/bindings/wasm/check/check.mjs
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

`KEEPCLONE_WEB_URL`, the server address a device is given and a body
limit above the per-blob cap are all a reverse proxy needs; nothing in
the backend's image knows which layout it is behind. The body limit is
the one a phone cannot check: a proxy below the cap refuses pictures
the server would take
([`backend/README.md`](../../backend/README.md#bounding-one-blob),
"Bounding one blob", has the setting and what a phone shows).

**Two subdomains.** `api.example.com` to the backend port, and the
browser's client on `notes.example.com` once it exists; set
`KEEPCLONE_WEB_URL` to the second. The origins differ, so every call a
browser makes preflights and the backend's policy is what allows it. A
phone is given `https://api.example.com`.

**One domain, one prefix.** `example.com/api/` to the backend port, the
proxy stripping `/api` before forwarding, and the browser's client at
`example.com/`. Then the server address is `https://example.com/api`, and
`KEEPCLONE_WEB_URL` can be left out entirely: same origin, so nothing ever
preflights. What this needs from the client is that a server address's
base path survives, and the core's does: every request is the address
with the endpoint's path appended (`format!("{base_url}{path}")` in
`keepclone-core/src/api.rs` and `keepclone-sync/src/http.rs`), never a
URL resolved against it — which would turn `https://example.com/api` into
`https://example.com/sync/push` — and enrolment trims a trailing `/`
before it keeps the address.

## Running one beside the shared stack

The compose project is machine-wide, so `docker compose up --build` from
the root replaces the stack every other checkout is using. A stack of your
own is a project name and two ports — both, because the allowed origin
defaults from `WEB_PORT`:

```sh
WEB_PORT=9091 BACKEND_PORT=8091 docker compose -p keepclone-mine up --build -d
cd backend && python3 tool/smoke_test.py \
    --base-url http://localhost:8091 --web-url http://localhost:9091
docker compose -p keepclone-mine down -v
```
