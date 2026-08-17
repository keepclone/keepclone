# server — one endpoint, and the floor under every other one

`GET /server/info`, and `ApiVersionFilter`, which refuses a client whose
API version is below the floor this build declares.

## Why the two are one slice

They are the same subject seen twice: what this deployment is, and what it
will still talk to. The endpoint publishes the version and the floor so a
client can find out before it is refused, and the filter is what does the
refusing. Splitting them would put the number in one slice and its meaning
in another.

`/server/info` is also the only anonymous read on the server. It is what a
client asks before it has an account, which is why it answers whether
registration is open — a question whose answer belongs to `account/` and is
reached through `RegistrationPolicy`.

## What a change here obliges

**Raising the floor is a wire decision, not a constant.** It refuses every
older client outright, and the refusal is the only thing those clients will
ever see from this server again. `doc/architecture/versioning.md` holds the
rule; the client's half is its own version negotiation.

**The refusal carries its own body**, `ApiVersionErrorResponse`, rather than
the plain `{"error": "..."}` shape: a client that is too old needs the floor
and the current version to say anything useful to a person.
