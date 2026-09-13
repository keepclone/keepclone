# Attachments, from a one-line inventory row to ten tasks

> **Outdated in part — read
> [`2026-09-13-attachments-simplified.md`](2026-09-13-attachments-simplified.md)
> first.** No longer true: deduplication, collecting orphans by a sweep
> and its rails, a note held until its blobs are stored, and fetching
> blobs only when drawn. Still true: where a note's reference lives, and
> what the server may count. ADR-0014 is the current record.

- **Area**: system
- **Date**: 2026-09-10
- **Occasion**: preparing `F015`, the last task in v2, whose own
  `ai_confidence_reason` said it had never been examined against the code

## The question

ADR-0014 designed attachments in 2026-08-01 and nothing was built. `F015`
carried the whole of it — client-side encryption, upload and download
endpoints, a local cache, reference counting for purge, and rendering in
the editor — as five acceptance criteria with no seam named. The session
asked what each of those actually is, and the answer moved the task from
"prepare it" to "split it".

The starting misreading worth recording: **attachments looked like import
work**. `F015` sat in E12 and in v3 until 2026-08-25. It is not — the
importer merely consumes it, and Takeout delivers Keep drawings as ordinary
PNG and JPEG files, so what an import needs is the ability to *hold and
draw an image*, not a drawing canvas.

## Where the reference lives

The first real fork, and the one everything else turned out to rest on.

```yaml
chosen: >-
  `attachments: [{hash, mime, w, h}, ...]` — a list on the note payload,
  beside `title` and `document`.
rejected: >-
  Inline AppFlowy image nodes, positioned in the text flow.
```

Three reasons, in the order they mattered:

- **It is how Keep renders.** Attachments are a grid above the title, never
  interleaved with body text. Inline nodes would be *more* expressive than
  the app this one is measured against, which is not a feature.
- **AppFlowy stays untouched.** No custom node builder, and `holdsContent`
  and `NotePreview` keep meaning what they mean.
- **Garbage collection stands on it.** "Which hashes does this note
  reference" becomes one field read rather than a document walk, on every
  note in the account. That is not a micro-optimisation — it is what makes
  the collection algorithm below possible at all.

The consequence to carry: **an empty note holding a photograph is not
empty.** `holdsContent` asks for a title or body text today, and `F006`
discards a new note with neither.

## What the server may count

The maintainer asked for storage per account *and* per note, server-side,
to enforce quotas. Working out what is actually available split the
question in three:

```text
per account, snapshots + blobs   sum(length(content_json)) + sum(octet_length(bytes))
                                 ✔ blind, exact, enforceable
per record (= per note), snapshots  group by record_id
                                 ✔ blind — F027 already builds this
per note, INCLUDING its blobs    ✘ needs the reference set, which is
                                   ADR-0014 r4 / ADR-0001. Client-side only.
```

So a quota is enforceable and a per-note-with-blobs figure is not a server
number. The client joins the two, and **dedup makes "per note" ambiguous
even there**: one image in three notes is one stored blob. It is charged to
all three — a note's figure answers "what does this note hold", the account
figure answers "what are you storing", and the two deliberately do not sum.
Splitting evenly was rejected for producing fractional bytes that change
when an unrelated note is deleted; charging the oldest referencing note was
rejected for making two of the three deletions look free.

**The quota requirement killed an option elsewhere.** "Never delete blobs"
was on the table as the trivially safe answer to garbage collection. With a
ceiling in place, an account that reaches it could never get back under, so
collection stopped being deferrable and became load-bearing.

## How a device finds an orphan

Only the client can see which hashes a document references (ADR-0014 r4),
which reads at first like it needs either a synced index record or a manual
management screen. It needs neither:

```text
reference set   every note record the device pulled carries its own
                `attachments` list. Notes are capped at 1 MiB and every
                device pulls every record, so a caught-up device knows the
                COMPLETE reference set having downloaded zero blob bytes.
stored set      the server lists (hash, size). Listing hashes and byte
                counts reads nothing.
orphans         stored set − reference set
```

Blob *bytes* are cached lazily — only what something draws. A device holds
the whole reference set while caching almost none of it.

### The four rails, each against its own race

The rails were not designed as a set. Each was added because a concrete
failure survived the ones before it.

1. **The pull came back empty.** Otherwise the reference set is merely
   local.
2. **No quarantined or held records.** An unreadable record's hashes are
   invisible and would look orphaned (ADR-0024, ADR-0030). A *trashed* note
   is fine — it still carries its list and is restorable.
3. **`observed_seq` on the proposal; the server refuses if
   `accounts.last_seq` moved.** This is the maintainer's contribution and it
   replaced a probabilistic rail with an exact one. `seq` is per-account
   (`accounts.last_seq`, read by `SnapshotsRepository.maxSeq`) and B022
   already does this at record scope.
4. **The server refuses a blob younger than a grace window.** Rail 3 cannot
   see an upload, because **a blob upload consumes no `seq`**:

```text
sibling          this device                server
   |                  |                  last_seq = N
upload blob H ───────────────────────────────▶  (no seq consumed)
   |             pull ─────────────────────▶
   |                  ◀── empty, head = N        caught up ✓
   |             delete H, observed_seq = N ──▶
   |                  ◀── accepted            last_seq == N, check passes
push note→H ─────────────────────────────────▶  seq N+1
                                             note references a blob that is gone
```

**Making an upload consume a `seq` was rejected** — it closes the race at
source and breaks two things: `pull`'s cursor would chase a head that no
row ever reaches, and `KeyMaterialService` reads `lastSeq > 0` as "this
account has records", so an upload would make a note-less account look
populated.

The residual race — a device that uploads, goes offline past the window,
and pushes afterwards — is handled by **healing rather than preventing**. A
device pins the blobs it attached until the server confirms them, so it can
re-upload one the server no longer has. The cost becomes a round trip
instead of an image.

## What ordering the wire needs

A note referencing a hash the server does not have is a note a sibling
cannot render. Three options; the first was chosen:

```yaml
hold_the_outbox: >-
  ADR-0028 already gates the outbox with typed reasons. A new reason holds
  the note until its blobs are stored. Local device draws the image
  immediately; F046's screen already reports holds.
push_anyway: >-
  Rejected: a sibling shows a broken image for as long as the uploading
  device stays offline, and cannot tell "not yet" from "gone".
upload_synchronously: >-
  Rejected: it contradicts "being offline is an expected state in this
  project" — you could not attach an image on a plane.
```

**That choice exposed a gap nothing owned**, and it is the one finding here
that was not asked for. `F068` refuses an oversized upload, and ADR-0028 §3
files quota under *temporary* — "unreachable, 5xx, 429, quota — leaves rows
queued". That was written on 2026-08-09 when quota meant a **rate limit**,
where it is right. A **storage** quota does not free itself by waiting, so
under the temporary rule the outbox would retry forever and tell the user
nothing they could act on. `F035` repeats the same reading.

## Link previews

Keep previews a pasted URL. Keep fetches it on Google's servers; this
server is blind, so the client would fetch it — telling that site, from the
user's own IP, that they pasted its URL. Decided: **build it, fetch
client-side, behind a setting that is off by default**, with
`doc/security.md` stating what turning it on reveals. Not built, and not
recorded as an ADR: it binds one v4 feature, and its home is the security
doc when `F076` lands.

## Why this is ten tasks

The split was not by size but by seam. `A → B → C` is a chain because each
genuinely cannot start without the last: a table to upload to, a pipeline to
upload with, a record to reference from. Everything after `C` is parallel,
and the milestone boundary falls where **import losslessness** does — v3
needs to hold and draw an image and to *play* an audio file; it does not
need a canvas or a recorder. That is why `F073` (playback) and `F075`
(recording) are separate tasks in different milestones, having arrived as
one item.

## Outcome

```yaml
decisions:
  - a note's attachments are a list on its record, not nodes in its document
  - the outbox holds a note until its blobs are stored server-side
  - blobs are bytea in Postgres, not a blob directory or object storage
  - the server may count per-account and per-record bytes; per-note
    including blobs is client-side only, and no column may make it otherwise
  - a deduplicated blob is charged to every note referencing it, so per-note
    figures and the account total deliberately do not sum
  - orphan collection runs on four rails and heals its residual race by
    re-upload; a blob upload does not consume a seq
  - link previews are built, client-side, behind an off-by-default setting

adr_revisions_owed:
  - ADR-0014 — bytea, the four rails, the rejected seq-consuming upload,
    and the counting boundary. Stays built:none. Owed by D011
  - ADR-0028 — the new hold reason (D011); and §3's "quota" under temporary,
    which a storage quota is not (F077)
  - a new record for the reference shape, touching ADR-0011 and ADR-0026
    (D011)

tasks:
  - D011  record the design before it is built        v2
  - F068  the blob table and its endpoints            v2
  - F027  metrics, widened to account totals          v2  (was v4)
  - F069  seal, cache, upload, the hold, pinning      v2
  - F070  the reference on the record, and drawing it v2
  - F071  orphan collection, and ADR-0014's revision  v2
  - F072  add an image, camera or gallery             v2
  - F077  a refused attachment, and a full account    v2
  - F073  play an audio attachment                    v3
  - F074  the drawing canvas                          v4
  - F075  record audio                                v4
  - F076  link previews                               v4
  - F015  deprecated; it holds the session record

still_open:
  - whether an ADR-0026 format generation is owed for the new payload field,
    or whether it is additive. An older reader that round-trips a note would
    silently drop attachments a newer device attached, which argues for a
    generation. F070's to settle
  - whether the blob store is its own backend slice under ADR-0025 or lives
    in sync/. F068's to settle
  - cache eviction for blobs this device did not attach. F069's
  - whether "account full" is a third classification in ADR-0028 or a
    re-reading of temporary. F077's
  - whether transcription is in scope for recording at all. Keep transcribes
    what it records, and ADR-0001 means it would have to run on-device —
    the difference between a feature and a milestone. F075's
```
