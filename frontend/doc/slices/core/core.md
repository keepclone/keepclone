# core — what every slice is allowed to use

```text
module.dart      the Module interface every slice's wiring implements
transactor.dart  Transactor, and the one implementation over AppDatabase
crypto/          the suite, HKDF, Argon2id — primitives, no policy
network/         the http client, and the API version header
theme/           where colors are decided, and the only place
lifecycle/       the leaving-foreground and app-exit hook, and the one
                 that holds a closing browser tab
database/        the key-value table shared by two slices
logging/, util/  the logger, name ordering, relative time, rank-between
```

## The rule that makes it core

**Nothing here knows what a note is.** A file earns its place by being
needed by two slices and by carrying no feature's rules — a primitive, an
interface, a formatting helper. Something used by one slice belongs in that
slice, even if it looks generic; that is the cheapest way to keep this from
becoming the drawer everything lands in.

## The one inversion

`core/transactor.dart` imports `database/app_database.dart`, which is the
only edge in the client pointing from the shared layer at a slice.
`Transactor.run` is one method backed by `AppDatabase.transaction`, injected
so a service never imports the database — business logic that can reach
`AppDatabase` can reach every table in the app — and so a test can prove a
rollback without owning a database. `DatabaseTransactor` also marks its
zone, which is how `RecordGateway` several calls further down can tell a
transaction is open and refuse to mark a record dirty outside one.

## What a change here obliges

**A hardcoded `Color` in a widget is a bug in one brightness or the other.**
Colors come from the scheme, and the ones that carry meaning rather than
style go in the `StatusColors` theme extension —
`core/theme/app_theme.dart` argues why, and it is worth reading before
adding a token.

**`core/` is imported by everything**, so a breaking change here is a
breaking change everywhere. It is also the slice where a widening of a
signature is cheapest to get wrong quietly.
