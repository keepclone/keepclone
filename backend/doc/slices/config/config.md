# config — composition, and no wire contract of its own

Three files: `SecurityConfig.kt`, which orders the filter chain,
`ApiExceptionHandler.kt`, which maps a refusal onto a response body, and
`WebOriginProperties.kt`, the one browser origin the chain's CORS policy
allows. It publishes nothing and no other slice imports it.

## Why it has seven edges

It is a composition root, so it reaches into every slice that contributes a
filter or an exception, and those seven edges are the rule here rather than
drift. The port table this registry replaced listed four edges and did not
have them, which is what a table maintained by hand does.

What it takes is deliberately thin: a filter class and an exception type.
It takes no service and no repository, so the chain can be reordered
without any slice noticing.

## What a change here obliges

**A new exception needs a case here or it reaches the client as a 500.**
That is the failure this slice exists to prevent, and it is silent — the
endpoint works, the refusal arrives as the wrong status with a body nothing
parses. Every refusal a controller can raise has a case in
`ApiExceptionHandler`; add both in one pass. The one exception is
`sync/`, which nothing may point into (ADR-0025): `SyncController` maps
its record delete's two refusals itself, in the same shape.

**Filter order is load-bearing.** The version floor answers before
authentication does, so a client too old to be understood is told to
upgrade rather than told its token is bad. Moving a filter changes which
refusal a caller sees.

**The CORS policy runs ahead of both filters**, which is what makes it
work at all: a browser's preflight carries no token and no API version, so
a policy placed after either would be refused before it could answer. What
it allows is one origin, `keepclone.web.url`, and the methods and headers
the client actually sends — `doc/architecture/deployment.md` is where the
origin, its variable and the isolation pair a browser's page needs are
described.
