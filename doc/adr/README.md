# Decisions (ADRs)

Choices that are settled, with the reasoning that settled them. Read this
index before starting work — every change has to leave these intact.

Reopening one is fine. Doing it without knowing what it costs is not. Each
entry says what it would take to change.

The security posture these decisions add up to is described in
[`doc/security.md`](../security.md).

The rules for editing these files are in the root
[`CLAUDE.md`](../../CLAUDE.md) under "Decisions (ADRs)". The short version:
never change one in isolation, argue it before writing it down, keep
supersede links pointing both ways, and update
[`doc/architecture.md`](../architecture.md) in the same pass.

## The system

| # | Decision | Status |
|---|---|---|
| [0001](0001-server-never-reads-note-content.md) | The server never reads note content | Accepted |
| [0002](0002-notes-sync-as-whole-snapshots.md) | Notes sync as whole snapshots, not editor operations | Accepted, revised |
| [0011](0011-one-snapshot-per-note.md) | One snapshot per note — no note/document split on the wire | Accepted |
| [0012](0012-blind-append-only-log.md) | The change log records only what the server must know | Accepted, revised, built |
| [0013](0013-deletion-via-tombstone-and-purge.md) | Deletion converges through trashed state; purge is a separate act | Accepted, revised, built |
| [0014](0014-attachments-as-content-addressed-blobs.md) | Attachments are content-addressed blobs, not inlined content | Accepted, unbuilt |
| [0015](0015-ordering-via-rank-strings.md) | Note ordering is client-side rank strings | Accepted |
| [0016](0016-snapshot-cadence-and-retention.md) | Full history is kept; cadence is 5s plus a commit on close | Accepted, policy deferred |
| [0017](0017-labels-are-entities.md) | Labels are entities locally; label sync is deferred | Superseded by [0018](0018-records-on-the-wire.md) |
| [0018](0018-records-on-the-wire.md) | Records on the wire; notes, labels and settings are all records | Accepted, revised |
| [0021](0021-foreground-sync-and-best-effort-delivery.md) | Sync runs in the foreground; delivery is best-effort on the way out | Accepted, background delivery deferred |
| [0023](0023-records-route-to-their-domain.md) | Features reach the wire through one record gateway | Accepted, revised, built |
| [0024](0024-unapplicable-records-are-quarantined.md) | A record that cannot be applied is quarantined, not skipped | Accepted, revised, built |
| [0026](0026-payload-format-versioning.md) | Payload formats are versioned; readers degrade deliberately | Accepted, revised, built (client) |
| [0027](0027-fork-detection-and-resolution.md) | Concurrent edits fork and are kept — never silently lost | Accepted, revised, built |
| [0028](0028-outbox-gate.md) | The outbox is gated; a held row carries a typed reason | Accepted, revised, built |
| [0029](0029-api-version-negotiation.md) | The API version rides every request; /server/info names the floor | Accepted, revised, built |
| [0030](0030-versions-arriving-under-a-live-editor.md) | A version arriving under a live editor is held, not applied | Accepted, revised, built |

## Auth and deployment

| # | Decision | Status |
|---|---|---|
| [0003](0003-opaque-per-device-tokens.md) | Auth is opaque per-device tokens, not JWT | Accepted, revised |
| [0004](0004-registration-is-open.md) | Registration is open | Accepted, revised |
| [0019](0019-api-keys-not-passwords.md) | Accounts authenticate with an API key, not email and password | Accepted, revised |

## Encryption

| # | Decision | Status |
|---|---|---|
| [0005](0005-end-to-end-encryption-is-always-on.md) | End-to-end encryption is always on | Accepted, built |
| [0020](0020-key-management.md) | A passphrase-wrapped keyring, one recovery kit, no escrow | Accepted, built; sharing and rotation deferred |

## Client

| # | Decision | Status |
|---|---|---|
| [0006](0006-appflowy-editor-stays.md) | AppFlowy Editor stays | Accepted |
| [0007](0007-checklists-are-a-view.md) | Checklists are a view over one content model | Accepted |
| [0008](0008-auth-token-in-secure-storage.md) | The auth token lives in the platform keychain | Accepted, revised |
| [0009](0009-no-router-until-needed.md) | No router until there is a navigation need | Accepted |
| [0022](0022-features-are-modules.md) | Every feature is a module that wires itself | Accepted, revised; binding on new work |

## Backend

| # | Decision | Status |
|---|---|---|
| [0025](0025-backend-slices-own-their-tables.md) | A backend slice owns its tables and is reached by a named call | Accepted, built |

## Build

| # | Decision | Status |
|---|---|---|
| [0010](0010-toolchains-pinned-in-repo.md) | Toolchains are pinned in-repo | Accepted |
