# Versioning

Two version numbers, deliberately unrelated. One rides **inside** the
encrypted payload and says which generation of the app wrote it; the other
rides **on** the request and says which contract the client speaks. The
server can read only the second.

## The payload format generation

Every payload carries `format` with `min_read`/`min_write` in the header
sealed in front of its document, beside its `type`
([`records.md`](records.md)).

**The format generation is one project-wide integer, currently 1**; it bumps
only on a change that breaks decoding, additive changes ride the round-trip
rule instead, and the bump is recorded here and in
[ADR-0026](../adr/0026-payload-format-versioning.md). A note's payload in
generation 1 is the CRDT document of ADR-0039, not a snapshot before it:
no production data was written in the older shape, so nothing needed a
bump.

The three format fields are **required on every payload**, from the first
release, so that "absent" never has to be given a meaning: a payload without
them is malformed and is held rather than guessed at. A reader compares them
against the generation its decoders for *that type* were written for and
lands on one of four rungs — apply natively, apply and carry the writer's
unknown fields through the next edit, apply read-only with the record's
outbox frozen, or hold and wait for the app upgrade. What each rung costs and
why is [ADR-0026](../adr/0026-payload-format-versioning.md); how the core's
engine does it is in
[`core/doc/architecture/sync.md`](../../core/doc/architecture/sync.md).
**The hold is the only warning** — devices do not announce their generations
to each other, for the reason recorded in that ADR's revisions — so a held
record names itself and its remedy, and the sync-status surface presents it.

## The API version floor

The client–server contract is versioned separately: a
`Keepclone-Api-Version` header on every request, with the floor on
`/server/info` ([ADR-0029](../adr/0029-api-version-negotiation.md)).

**That floor is enforced per request, before authentication.** A client
below it — or one declaring nothing, which is every build that predates the
header — gets **426** naming `min_api_version` and `api_version`, so it can
say *update the app* rather than *something went wrong*. Two paths are
exempt: `/server/info`, because enforcing the floor on the endpoint that
carries the explanation would lock out the client that needs it, and
`/actuator/health`, because a liveness probe is the operator's business and
not a client's. The floor is `keepclone.server.api.min-version`, default 1,
and raising it is how a self-hosted operator retires a broken build without
touching devices. The client checks it once before enrolment and stops its
sync loop if one arrives mid-session — below-floor is a stop, never a retry,
and it blames no queued row.

**A field the server checks only when a client sends it does not move the
floor**; a field it requires refuses every build predating it, which is what
the additive rule exists to prevent. A push row's `kind`, a
checkpoint's `pulled_through_seq` and a record delete's `applied_seq`
([`wire-contract.md`](wire-contract.md)) are required at floor 1 all the
same, because no build without them shipped.
