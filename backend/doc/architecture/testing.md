# Testing

```shell
./gradlew test                     # unit + Testcontainers integration tests
cd .. && docker compose up --build -d   # run the stack, from the repo root
python3 tool/smoke_test.py         # end-to-end checks over HTTP
```

`tool/smoke_test.py` is the closest analogue to the client's
`tool/golden_path_check.py`: it drives a real server the way a client would —
two devices under one account, push, cross-device pull, echo suppression,
idempotent replay, cross-account isolation — using only the standard library
so CI needs nothing installed.

The two meet in the middle rather than overlap. This one drives the API with
no client involved; that one drives the client on a device, and enrols it on
*this* server — so a backend has to be up for it to run at all, and between
them the wire is exercised from both ends.

On the client side, `frontend/test_live/live_backend_sync_test.dart` runs
the *real* client sync stack against this backend and is the only check that
can catch the two sides disagreeing about the wire format. It is not part of
the client's default suite: it lives outside `frontend/test/`, is run on
purpose, and fails rather than skips when the stack it needs is missing or
older than the branch it is checking.

## Constructor injection in a test class wants `@Autowired` on the constructor

```yaml
trap:
  binds:
    - backend/src/test/kotlin/com/keepclone/backend/**
```

Not on the parameters. Spring's default
`TestConstructor.AutowireMode.ANNOTATED` accepts either, but Kotlin 2.3
warns on the parameter form (`KT-73255`): an annotation on a `val` parameter
will start applying to the backing field too. `class FooTest @Autowired
constructor(...)` says the same thing without the ambiguity.
