# Decisions (ADRs)

Choices that are settled, with the reasoning that settled them. Read this
index before starting work — every change has to leave these intact.

Reopening one is fine. Doing it without knowing what it costs is not. Each
entry says what it would take to change.

The security posture these decisions add up to is described in
[`doc/security.md`](../security.md).

The rules for editing these files are in [`00-RULES.md`](00-RULES.md) —
never change one in isolation, argue it before writing it down, keep
supersede links pointing both ways in prose, and update
[`doc/architecture.md`](../architecture.md) in the same pass. The record
format is [`schema.yml`](schema.yml), and the `area` vocabulary both
directories share is [`doc/areas.yml`](../areas.yml).

## The decisions

Every record carries its own `area` and `status`, so this table is a view
over the frontmatter rather than a second source of it, and
**`cairn adr list --table` renders it** from the records. It prints
to stdout: the file stays hand-kept, so adding a decision is a paste
rather than a build step, and the frontmatter is what the two are
reconciled against.

Reading the index is not the only way in. `cairn adr for <path>`
names the records that bind a file or a directory, which is the question
this table gets opened for; `cairn adr graph <id>` adds the edges in
both directions. cairn's own
[`doc/reference/adr.md`](../../../cairn/doc/reference/adr.md) is the
reference.

Area says which part of the project a decision binds — *System* for what
crosses the wire and how both sides agree on it, *Auth* for identity and
access, *Encryption* for the key hierarchy, *Client* and *Backend* for what
is local to one side, *Build* for the toolchain. The definitions, and each
value's open-source projection, are in [`doc/areas.yml`](../areas.yml).

The Status column renders two fields that are no longer one. `status` says
whether the decision stands — *Accepted* or *Superseded*. `built` says
whether the code does it yet: *built* includes a decision to leave
something out, where not having the thing is the point, and *not built*
means it is settled and nothing implements it yet. A trailing clause is
that record's `built_note`, naming the part that is missing or was
deliberately deferred. Revision history is not a status: it lives in each
record's `## Revisions` section and in git.

| # | Decision | Area | Status |
|---|---|---|---|
| [0001](0001-server-never-reads-note-content.md) | The server never reads note content | System | Accepted, built |
| [0002](0002-notes-sync-as-whole-snapshots.md) | Notes sync as whole snapshots, not editor operations | System | Superseded by [0040](0040-notes-sync-as-encrypted-deltas-and-checkpoints.md) |
| [0003](0003-opaque-per-device-tokens.md) | Auth is opaque per-device tokens, not JWT | Auth | Accepted, built |
| [0004](0004-registration-is-open.md) | Registration is open | Auth | Accepted, built |
| [0005](0005-end-to-end-encryption-is-always-on.md) | End-to-end encryption is always on | Encryption | Accepted, built |
| [0006](0006-appflowy-editor-stays.md) | AppFlowy Editor stays | Client | Superseded by [0039](0039-a-note-is-a-crdt-document-of-our-own.md) |
| [0007](0007-checklists-are-a-view.md) | Checklists are a view over one content model, not a second note kind | Client | Superseded by [0039](0039-a-note-is-a-crdt-document-of-our-own.md) |
| [0008](0008-auth-token-in-secure-storage.md) | The auth token lives in the platform keychain | Client | Accepted, built |
| [0009](0009-no-router-until-needed.md) | No router until there is a navigation need | Client | Accepted, built |
| [0010](0010-toolchains-pinned-in-repo.md) | Toolchains are pinned in-repo | Build | Accepted, built |
| [0011](0011-one-snapshot-per-note.md) | One snapshot per note — no note/document split on the wire | System | Superseded by [0040](0040-notes-sync-as-encrypted-deltas-and-checkpoints.md) |
| [0012](0012-blind-append-only-log.md) | The change log records only what the server must know | System | Accepted, built |
| [0013](0013-deletion-via-tombstone-and-purge.md) | Deletion converges through trashed state; purge is a separate act | System | Accepted, built |
| [0014](0014-attachments-as-content-addressed-blobs.md) | Attachments are content-addressed blobs, each belonging to one note | System | Accepted, built |
| [0015](0015-ordering-via-rank-strings.md) | Note ordering is client-side rank strings | System | Accepted, partly built; minting, the manual order and the drag that writes it all ship; the rebalance in "Rebalancing" is not built and no task exists for it; nor is "Every note has a rank" (T112) |
| [0016](0016-snapshot-cadence-and-retention.md) | Full history is kept; cadence is 5s plus a commit on close | System | Accepted, partly built; the server's retention and the core's horizon are built, the history view is F089's |
| [0017](0017-labels-are-entities.md) | Labels are entities locally; label sync is deferred | System | Superseded by [0018](0018-records-on-the-wire.md) |
| [0018](0018-records-on-the-wire.md) | Records on the wire; notes, labels and settings are all records | System | Accepted, partly built; every record syncs from the core as a document, no shell syncs through it yet |
| [0019](0019-api-keys-not-passwords.md) | Accounts authenticate with an API key, not email and password | Auth | Accepted, built |
| [0020](0020-key-management.md) | A passphrase-wrapped keyring, one recovery kit, no escrow | Encryption | Accepted, partly built; sharing and key rotation are designed and deliberately not built |
| [0021](0021-foreground-sync-and-best-effort-delivery.md) | Sync runs in the foreground; delivery is best-effort on the way out | System | Accepted, partly built; platform-scheduled background delivery is deferred, not rejected |
| [0022](0022-features-are-modules.md) | Every feature is a module that wires itself | Client | Superseded by [0038](0038-one-rust-core-and-a-shell-per-platform.md) |
| [0023](0023-records-route-to-their-domain.md) | Features reach the wire through one record gateway | System | Accepted, built |
| [0024](0024-unapplicable-records-are-quarantined.md) | A record that cannot be applied is quarantined, not skipped | System | Accepted, built |
| [0025](0025-backend-slices-own-their-tables.md) | A backend slice owns its tables and is reached by a named call | Backend | Accepted, built |
| [0026](0026-payload-format-versioning.md) | Payload formats are versioned; readers degrade deliberately | System | Accepted, built |
| [0027](0027-fork-detection-and-resolution.md) | Concurrent edits fork and are kept — never silently lost | System | Accepted, partly built; the core's copy and notice and the Android shell's review are built, the web shell's notice is not |
| [0028](0028-outbox-gate.md) | The outbox is gated; a held row carries a typed reason | System | Accepted, built |
| [0029](0029-api-version-negotiation.md) | The API version rides every request; /server/info names the floor | System | Accepted, built |
| [0030](0030-versions-arriving-under-a-live-editor.md) | A version arriving under a live editor is held, not applied | System | Superseded by [0040](0040-notes-sync-as-encrypted-deltas-and-checkpoints.md) |
| [0031](0031-a-card-from-the-core-a-layout-per-shell.md) | A card comes from the core, the layout from each shell | Client | Accepted, partly built; the core's card and the phone's masonry over it are, the DOM shell's CSS layout is not |
| [0032](0032-what-the-app-says-about-sync.md) | Sync is reported on two axes — what it is doing, and whether it can | Client | Accepted, partly built; "synced" both ways and a Sync now that tries every picture are not (B114, B149, F153) |
| [0033](0033-note-colour-is-a-hex-rendered-per-brightness.md) | A note's colour is a hex on the record, rendered per brightness | System | Accepted, built |
| [0034](0034-attachments-are-a-list-on-the-note-record.md) | A note's attachments are a list on its record, not nodes in its document | System | Accepted, built |
| [0035](0035-an-accounts-storage-is-bounded.md) | An account's storage is bounded per deployment, and the ceiling never refuses a way out | System | Accepted, built |
| [0036](0036-a-hosted-plan-is-a-blind-signed-entitlement.md) | A hosted plan reaches the server as a blind-signed entitlement, so the control plane never learns an account | Auth | Accepted, not built |
| [0037](0037-web-is-a-supported-target.md) | Web is a supported target, best-effort by construction | Client | Superseded by [0038](0038-one-rust-core-and-a-shell-per-platform.md) |
| [0038](0038-one-rust-core-and-a-shell-per-platform.md) | One Rust core, a DOM shell for the browser and desktop, a Flutter shell for phones | Client | Accepted, partly built; the workspace, the crypto suite and SQLite on both targets are; the document, sync, the ports and both shells are not |
| [0039](0039-a-note-is-a-crdt-document-of-our-own.md) | A note is a CRDT document of our own, and the core is its editor | Client | Accepted, partly built; the document crate is, on one body text with per-line attributes and a key and placement per checklist line, and the facade, the sync and the phone's shell reach it; the browser's shell is not, and a change of place still moves the edited time |
| [0040](0040-notes-sync-as-encrypted-deltas-and-checkpoints.md) | Every record syncs as encrypted CRDT deltas with checkpoints; the log stays blind and linear | System | Accepted, partly built; every record, the checkpoint policy and the horizon are built, the history view is F089's |
| [0041](0041-note-payloads-are-padded.md) | Record payloads are padded to a 512-byte floor and Padmé above it | Encryption | Accepted, built |
| [0042](0042-the-phones-tls-is-rustls-on-ring.md) | The phone's TLS is rustls on ring, with the platform verifier | Build | Accepted, built |
| [0043](0043-an-edit-is-counted-in-the-note-the-app-showed.md) | An edit is counted in the note as the app showed it, and the app keeps a caret only as a marker the core holds | Client | Accepted, partly built; the caret an edit answers is a bare offset with no marker behind it, so a remote edit landing before the app reads the note back moves it (B111) |