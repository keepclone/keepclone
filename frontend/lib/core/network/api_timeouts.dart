/// How long `ApiClient` waits for a response's headers before it reports a
/// server it cannot reach.
///
/// **This is what turns a dead route into a fact within seconds.** A server
/// whose address has stopped being routable — the ordinary case for a
/// self-hosted backend reached over a VPN — does not refuse the connection,
/// it swallows it, and the platform then spends its full SYN-retry budget
/// before giving up: measured at 2 m 10 s on Linux and Android, which is
/// how long the app went on claiming everything was synced.
///
/// Ten seconds, because nothing that arrives in this phase gets slower with
/// a larger answer. It covers connect, TLS, the request, and the server
/// thinking — none of which scale with the size of what comes back, so it
/// can be aggressive without cutting off a working server.
const Duration defaultHeadersTimeout = Duration(seconds: 10);

/// How long `ApiClient` waits for the body, once the headers have arrived.
///
/// Twice the headers budget, because this is the half a large first pull
/// page spends its time in and a slow connection is not a broken one. By
/// the time this applies, the server has already answered — so the failure
/// this bounds is a transfer that stalls, not a route that is gone.
///
/// Both phases exist on every platform. `BrowserClient.send` completes when
/// `fetch` resolves, which is when the headers are in; the body is a stream
/// read afterwards, exactly as `IOClient`'s is (`package:http` 1.6.0).
const Duration defaultBodyTimeout = Duration(seconds: 20);

/// How long a blob call may spend on the phase that carries the attachment.
///
/// **Which phase that is depends on the verb**, and the asymmetry is the
/// thing to know here. A request's body is written during `send`, so an
/// *upload* spends its 10 MiB before the headers ever come back and takes
/// this bound on the headers phase; a *download* has answered by then and
/// spends them on the body. The other phase keeps the default in both cases,
/// which is what leaves a dead route on a download a fact within seconds
/// still.
///
/// Two minutes: 10 MiB at roughly 85 kB/s. **It is a number chosen without
/// measurement**, and it buys the cost it names — a blob call to a route that
/// has gone away occupies a flush for that long, where the 20 s body bound
/// would have cut a working upload off on a phone connection instead. The
/// scheduler's in-flight guard means that shows as a flush that takes its
/// time, never as two.
const Duration blobBodyTimeout = Duration(minutes: 2);
