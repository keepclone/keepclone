# server — one endpoint, the floor under every other one, and the client

`GET /server/info`, and `ApiVersionFilter`, which refuses a client whose
API version is below the floor this build declares. Beside them,
`WebClientPaths`: what a browser may fetch before it has a token, which is
the web client this deployment serves at its root.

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

## Why the client's surface is here too

What a browser may fetch anonymously is the same question one step earlier:
what this deployment serves to something that is not yet a client at all.
`WebClientPaths` is one list, read by the security chain (permit) and by
`ApiVersionFilter` (exempt) — two rails that would otherwise each carry
their own copy of it. It is a constant and not a slice: a serving side that
grows code of its own — a resource handler, a header filter — is when to cut
one, and `backend/doc/architecture/web-client.md` is what it would take with
it.

## What a change here obliges

**Raising the floor is a wire decision, not a constant.** It refuses every
older client outright, and the refusal is the only thing those clients will
ever see from this server again. `doc/architecture/versioning.md` holds the
rule; the client's half is its own version negotiation.

**The refusal carries its own body**, `ApiVersionErrorResponse`, rather than
the plain `{"error": "..."}` shape: a client that is too old needs the floor
and the current version to say anything useful to a person.
