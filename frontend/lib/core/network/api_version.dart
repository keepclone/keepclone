/// The client–server contract this build speaks: endpoints, DTOs, the record
/// row shape, cursor semantics (`doc/adr/0029-api-version-negotiation.md`).
///
/// Bumped only by a breaking change to that contract; a new optional field or
/// a new endpoint is additive and leaves it alone.
///
/// Not the payload format generation (`doc/adr/0026-payload-format-versioning.md`),
/// which is a contract between *clients*, travels inside the ciphertext, and
/// the server never sees. The two move independently and answer different
/// questions, which is why neither rides the other's mechanism.
const int apiVersion = 1;

/// The header every request declares [apiVersion] in.
///
/// Prefixed with the project's own name rather than `X-`: this is
/// application-level information that will never be standardised, so the risk
/// worth insuring against is a future registered header taking a generic name
/// out from under us.
const String apiVersionHeader = 'Keepclone-Api-Version';

/// The status a server sends a client below its floor.
///
/// One definition, because two things ask about it: `ApiException` so a
/// caller can recognise the fact, and the sync classifier so it can route it
/// as neither temporary nor permanent.
const int upgradeRequiredStatus = 426;
