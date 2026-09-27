# server — one endpoint, and the floor under every other one

`GET /server/info`, and `ApiVersionFilter`, which refuses a client whose
API version is below the floor this build declares.

## Why the two are one slice

They are the same subject seen twice: what this deployment is, and what it
will still talk to. The endpoint publishes the version and the floor so a
client can find out before it is refused, and the filter is what does the
refusing. Splitting them would put the number in one slice and its meaning
in another.

`/server/info` is the only anonymous *endpoint* on the server. It is what a
client asks before it has an account, which is why it answers whether
registration is open — a question whose answer belongs to `account/` and is
reached through `RegistrationPolicy`.

It also publishes `max_blob_bytes`, the largest blob `attachment/` will
store, read from `AttachmentProperties`. A client that knew only a number
of its own would seal and upload a picture this server then refuses with a
413 for good; with the server's number it refuses the picture on the
device, before sealing it. A signed-in client reads it too, once per open
session, which is why it sits on the one anonymous answer rather than
behind a token.

## Why no browser's files are here

They were, briefly: this slice published the list of what a page load may
fetch, because the backend served the client at its root. It does not any
more — the app is an image of its own and this server answers nothing but
its API ([ADR-0037](../../../../doc/adr/0037-web-is-a-supported-target.md)
r4, and `doc/architecture/deployment.md`). What a browser may fetch is
nginx's question now, and the only browser-shaped thing left on this side
is the CORS policy, which belongs to the chain that enforces it and lives
in `config/`.

## What a change here obliges

**Raising the floor is a wire decision, not a constant.** It refuses every
older client outright, and the refusal is the only thing those clients will
ever see from this server again. `doc/architecture/versioning.md` holds the
rule; the client's half is its own version negotiation.

**The refusal carries its own body**, `ApiVersionErrorResponse`, rather than
the plain `{"error": "..."}` shape: a client that is too old needs the floor
and the current version to say anything useful to a person.
