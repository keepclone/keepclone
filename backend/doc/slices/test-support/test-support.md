# test-support — the container, and the client that drives the API

```text
PostgresTest      the Testcontainers base every integration test extends
ApiTestClient     enrol, push, pull — the API as a test calls it
```

## Why it is a slice with no `may_depend_on`

It sits entirely in the test root, and the dependency rule governs the
source roots only (`doc/architecture/slices/schema.yml`). A test constructs
the collaborators of the thing it exercises, and this slice exists to do
exactly that for every other one — recording each of those constructions as
a port would fill the registry with fixtures.

It is registered all the same, because the coverage rule has no exemptions:
every tracked file under `backend/src` belongs to exactly one slice, and
`bin/cairn context` has to be able to answer for a test file too.

## What a change here obliges

**Tests drive HTTP, not services**, so the real wire contract — including
Jackson's snake_case naming — is what they exercise. `ApiTestClient` is
where that stays true; a test that reaches past it into a service is
testing something the client cannot call.

**The container is real Postgres**, never an in-memory substitute: the
behaviour worth testing here — `on conflict`, advisory locks, a shared
counter — is Postgres behaviour. `./gradlew test` therefore needs a Docker
daemon, and a failure that reads like a connection error is usually that.
