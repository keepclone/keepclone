-- Initial schema for the keepclone sync backend.
--
-- The server is deliberately "blind": it stores, orders, and distributes
-- snapshots without interpreting note content. That is what keeps end-to-end
-- encryption a client-side concern. The reasoning behind every choice here is
-- in doc/adr/ at the repo root -- start at 0011 (one snapshot per note) and
-- 0012 (what a log row is allowed to record).
--
-- Note what an account is not: there is no email, no password and no profile
-- (doc/adr/0019-api-keys-not-passwords.md). An account is a random id that
-- owns some opaque blobs, which is the whole of what this server needs to
-- know about a person.

create extension if not exists pgcrypto;

create table accounts (
    id            uuid primary key     default gen_random_uuid(),
    created_at    timestamptz  not null default now(),
    -- The highest sequence this account has allocated, bumped only under the
    -- account's advisory lock. It is incremented and read back in one
    -- statement, so the value it returns is the sequence just handed out, not
    -- the next free one -- 0 therefore means nothing has been written yet.
    --
    -- Deliberately not a Postgres sequence: a sequence does not roll back, so
    -- a failed push would burn numbers and leave a hole a client cannot tell
    -- apart from another device's write. A counter rolls back with its
    -- transaction, which keeps allocation contiguous -- and that contiguity
    -- is what makes a client's echo-suppression check exact rather than
    -- merely probable. Per-account rather than global, because one shared
    -- sequence would leak how much everyone else is writing.
    last_seq      bigint       not null default 0
);

-- The credential that enrols a device, never the one that authenticates a
-- request. A key is 256 random bits; only its SHA-256 is stored, so a dump
-- cannot be replayed. Full entropy in means no slow KDF is worth its cost --
-- the same reasoning auth_devices.token_hash rests on.
--
-- One-to-many from the start. There is one row in practice today, but a
-- signed-in device minting a short-lived key for a new one is the enrolment
-- flow worth not having to migrate into later.
create table account_keys (
    id           uuid primary key    default gen_random_uuid(),
    account_id   uuid        not null references accounts (id) on delete cascade,
    key_hash     varchar(64) not null unique,
    created_at   timestamptz not null default now(),
    -- Null until the key has enrolled something, which is what tells a user
    -- whether a key they are looking at is still waiting to be used.
    last_used_at timestamptz
);

create index idx_account_keys_account on account_keys (account_id);

-- The account's wrapped keys: one row, written by the first client and
-- replaced only when a passphrase is set or removed.
--
-- Its own table rather than a column on accounts, and the reason is access
-- pattern rather than normalisation: accounts.last_seq is read and written
-- under an advisory lock on every push, and an eagerly loaded blob on that row
-- would ride along on the hottest write path in the system
-- (doc/adr/0020-key-management.md).
--
-- material_json is as opaque as sync_snapshots.content_json -- never parsed,
-- validated, indexed or logged. The server neither generates nor understands
-- key material; a client uploads it and the server hands it back. It carries
-- the KDF salt and cost in the clear, which is necessary and harmless: a
-- joining device needs them before it can derive any record id, and a random
-- salt tells the server nothing.
--
-- No timestamp. When a passphrase last changed is an activity signal this
-- server has no use for, and nothing here reads one.
create table account_key_material (
    account_id    uuid primary key references accounts (id) on delete cascade,
    material_json text not null
);

-- One row per installation. There is deliberately no name here: a device's
-- human-readable name is personal data ("work laptop" names an employer), so
-- it lives in an `auth_devices` record where it is encrypted and synced like
-- everything else (doc/adr/0018-records-on-the-wire.md), keyed by device_id.
--
-- No sync state either. How far a device has pulled is sync's business and
-- lives in sync's own table below
-- (doc/adr/0025-backend-slices-own-their-tables.md). What is left here is
-- what auth needs to recognise a caller and decide whether to keep letting
-- it in.
create table auth_devices (
    id              uuid primary key    default gen_random_uuid(),
    account_id      uuid        not null references accounts (id) on delete cascade,
    device_id       varchar(64) not null,
    -- Which key let this device in. Answers "what did that key enrol" without
    -- implying a cascade: revoking a key must not sign out the devices it
    -- enrolled, or rotating one would become a mass logout.
    enrolled_via_key_id uuid references account_keys (id) on delete set null,
    token_hash      varchar(64) not null unique,
    created_at      timestamptz not null default now(),
    -- Written whenever a request authenticates, throttled, so it means "this
    -- device called the server" rather than "this device pulled". A device
    -- silent past the threshold is signed out, which is a security decision
    -- that doubles as the one thing stopping a phone in a drawer pinning
    -- every tombstone on its account forever.
    last_seen_at    timestamptz not null default now(),
    constraint uq_auth_devices_account_device unique (account_id, device_id)
);

-- Lets sync ask auth for devices enrolled since it last looked, instead of
-- enumerating the table. Without it that question is a sequential scan of
-- every device on the server.
create index idx_auth_devices_created_at on auth_devices (created_at);

-- The snapshot log: one row per record version, sync's own table
-- (doc/adr/0025-backend-slices-own-their-tables.md).
--
-- A *record* is whatever a client puts in it -- a note, the account's
-- labels, its settings. What a record is lives inside the encrypted payload,
-- so nothing here can tell them apart, and nothing here should ever be
-- written as though it could (doc/adr/0018-records-on-the-wire.md).
--
-- Note what is absent. No device id -- suppressing its own echo is the
-- client's job, and idempotency is keyed on a client-generated UUID that
-- needs no device qualifier. No timestamp -- ordering comes from seq, and a
-- per-write time is a precise activity timeline that buys the design
-- nothing. No record type -- that is the whole point.
--
-- What is present beyond the envelope is `kind`
-- (doc/adr/0040-notes-sync-as-encrypted-deltas-and-checkpoints.md): whether
-- a row is a document's full state or a change to it, which its size and
-- its place in seq already implied. It says nothing about what the record
-- is.
--
-- No pull position either. A checkpoint push says how far its writer had
-- pulled, and the push uses that to delete the deltas the checkpoint holds;
-- stored, it would be a per-row history of how far behind each writer was,
-- which a dump could read and nothing after the push needs.
create table sync_snapshots (
    seq              bigint      not null,
    account_id       uuid        not null references accounts (id) on delete cascade,
    record_id        varchar(64) not null,
    -- Never parsed, validated, indexed or logged. Null only on a tombstone.
    content_json     text,
    deleted          boolean     not null default false,
    -- Makes push retries idempotent: a push whose ack was lost in transit can
    -- be replayed verbatim without duplicating rows or consuming a sequence.
    client_change_id uuid        not null,
    -- 'checkpoint' or 'delta'. Null only on a tombstone, which is neither.
    kind             varchar(10),
    primary key (account_id, seq),
    constraint uq_sync_snapshots_idempotency unique (account_id, client_change_id),
    -- A tombstone carries no content, and content never sits on a deleted row.
    constraint ck_sync_snapshots_tombstone_is_empty
        check (deleted = (content_json is null)),
    constraint ck_sync_snapshots_kind
        check (kind in ('checkpoint', 'delta')),
    constraint ck_sync_snapshots_tombstone_has_no_kind
        check (deleted = (kind is null))
);

-- Covers the keyset scan in pull, the group-by used to find each record's
-- head, and fetch-by-id at bootstrap.
create index idx_sync_snapshots_account_record
    on sync_snapshots (account_id, record_id, seq);

-- Serves the question pull and records:fetch ask of every checkpoint -- is
-- there a later checkpoint of this record -- and the newest-checkpoint
-- lookup push makes. Checkpoints are a small fraction of the log, so the
-- partial index holds them alone.
create index idx_sync_snapshots_checkpoints
    on sync_snapshots (account_id, record_id, seq)
    where kind = 'checkpoint';

-- Narrows "which accounts could possibly have a tombstone to collect" from a
-- scan of the whole log to a scan of the tombstones, which are a tiny and
-- self-limiting fraction of it. That question is how the maintenance pass
-- finds its work, which is why it never needs to enumerate accounts.
create index idx_sync_snapshots_tombstone_accounts
    on sync_snapshots (account_id) where deleted;

-- How far each device has pulled: sync's own record, in sync's own table
-- (doc/adr/0025-backend-slices-own-their-tables.md). A row appears on a
-- device's first pull, or is seeded by the maintenance pass for one that
-- enrolled and then went quiet.
--
-- Deliberately no foreign key to devices. A cursor whose device is gone pins
-- tombstones that could have been dropped, which is storage and not
-- integrity, and an "on delete cascade" here would put sync's behaviour in a
-- migration that auth's code has no reason to look at. Sync reconciles
-- instead: its daily pass asks auth which of the ids it holds still exist,
-- and drops the rest. account_id does cascade, matching sync_snapshots --
-- that is this slice's own convention for its own tables, and nothing relies
-- on it for a revoked device.
create table sync_device_cursors (
    device_id       uuid primary key,
    account_id      uuid   not null references accounts (id) on delete cascade,
    -- A tombstone may only be dropped once every device is past it, so this
    -- is the column the whole of tombstone collection reads.
    last_pulled_seq bigint not null default 0
);

-- Serves "the lowest cursor on this account" as an index-only scan of one
-- row, which is what collection asks for once per candidate account.
create index idx_sync_device_cursors_account
    on sync_device_cursors (account_id, last_pulled_seq);

-- Where the maintenance pass left off, so seeding is a delta rather than a
-- full pass over every device that has ever enrolled.
--
-- One row, enforced by the check: this is a scalar that needs a home, not a
-- table anything will ever have two of. It starts at the epoch so the first
-- pass considers every device once. Losing or resetting it costs a wasted
-- query and nothing else -- seeding is an insert that does nothing on
-- conflict, and the pull path seeds a device's cursor itself.
create table sync_maintenance (
    singleton             boolean primary key  default true,
    devices_swept_through timestamptz not null default 'epoch',
    constraint ck_sync_maintenance_single_row check (singleton)
);

insert into sync_maintenance (singleton) values (true);
