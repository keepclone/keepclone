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

## A refused body on a real port has to outrun the sockets' buffers

```yaml
trap:
  binds:
    - backend/src/test/kotlin/com/keepclone/backend/attachment/TooLargeOverASocketTest.kt
```

MockMvc never runs Tomcat, so only a test on a real port sees what
`server.tomcat.max-swallow-size` does to a body the server refused. Such a
test passes whatever the swallow size is unless the body left unread is
well past it. When Tomcat stops reading and closes, what the client has
still to send goes into the two sockets' buffers, close to 10MB between
them on a loopback. A client that fits the rest in them finishes sending
and reads the 413 before the reset arrives. Measured on this suite's
client: 2MB and 9MB left unread past the swallow size passed; 11MB and
more past it failed with a broken pipe. Leave more than 20MB past the
swallow size the test means to catch.
