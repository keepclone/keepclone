# Backend Architecture

How the sync server is built. **The sync model itself is not described
here** — it spans both sides of the wire, so it lives once in
[`doc/architecture.md`](../../doc/architecture.md) at the repo root, with the
reasoning in [`doc/adr/`](../../doc/adr/README.md). Read that first; this
covers only what is local to the backend.

| Page | What you will find there |
|---|---|
| [What the server is](architecture/slices.md) | Its three jobs, everything it deliberately does not do, and why there are two persistence styles |
| [How it is cut](slices/README.md) | The nine slices, what each owns, the ports between them — the registry, one directory per slice, including the two ports a consumer declares |
| [Persistence](architecture/persistence.md) | The eight tables and their owners, plus the nine details that are load-bearing: sequence allocation, the advisory lock, `pull`'s read order, blob storage, the generated snapshot size, the blob marker an upload must not overwrite, the storage limit's row lock, idempotency, the empty-page cursor write |
| [Tombstone collection](architecture/tombstone-collection.md) | The daily seed / sweep / collect pass, and the three ways of getting its cursor set wrong |
| [Authentication](architecture/authentication.md) | API keys versus device tokens, why hashing is SHA-256, `last_seen_at`, the inactivity sign-out, open registration |
| [The web client](architecture/web-client.md) | What this server serves a browser at its root, the one list that lets it through both rails, the cache headers a build with no content hashes needs, and the isolation pair that decides where the client's database lives |
| [The API](architecture/api.md) | Every endpoint, and the rules that hold across all of them: the version floor, account-from-token, per-record push atomicity, the three size caps, the purge rails, deleting a blob and the marker it leaves, the blind storage figures |
| [What is not built yet](architecture/scope-and-limits.md) | The backend-specific half of the root doc's list |
| [Conventions](architecture/conventions.md) | Stack choices, Flyway's ownership of the schema, Testcontainers, tests that drive HTTP |
| [Testing](architecture/testing.md) | How to run them, and how `smoke_test.py` divides the wire with the client's own checks |

**The traps are on the pages their subjects are on.** The Boot 4, Jackson 3
and Testcontainers 2 upgrades are in
[`conventions.md`](architecture/conventions.md), pgjdbc's and the advisory
lock's in [`persistence.md`](architecture/persistence.md), the filter and
`SNAKE_CASE` ones in [`api.md`](architecture/api.md) — each under a heading
that states the claim, carrying the paths it is about.
`cairn context <path>` is what finds them, and
[`doc/architecture/traps/schema.yml`](../../doc/architecture/traps/schema.yml)
is the format.
