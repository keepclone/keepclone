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
