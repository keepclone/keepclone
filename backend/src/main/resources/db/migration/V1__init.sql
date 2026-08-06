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
-- the same reasoning devices.token_hash rests on.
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
-- material_json is as opaque as snapshots.content_json -- never parsed,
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
-- it lives in a `devices` record where it is encrypted and synced like
-- everything else (doc/adr/0018-records-on-the-wire.md), keyed by device_id.
create table devices (
    id              uuid primary key    default gen_random_uuid(),
    account_id      uuid        not null references accounts (id) on delete cascade,
    device_id       varchar(64) not null,
    -- Which key let this device in. Answers "what did that key enrol" without
    -- implying a cascade: revoking a key must not sign out the devices it
    -- enrolled, or rotating one would become a mass logout.
    enrolled_via_key_id uuid references account_keys (id) on delete set null,
    token_hash      varchar(64) not null unique,
    created_at      timestamptz not null default now(),
    last_seen_at    timestamptz not null default now(),
    -- How far this device has pulled. Load-bearing beyond bookkeeping: a
    -- tombstone may only be dropped once every device is past it, so a device
    -- that goes quiet forever is signed out rather than allowed to pin the
    -- whole set.
    last_pulled_seq bigint      not null default 0,
    constraint uq_devices_account_device unique (account_id, device_id)
);

-- The change log: one row per record version.
--
-- A *record* is whatever a client puts in it -- a note carrying its metadata
-- and document content, the account's whole label set, its settings. The
-- kind lives inside the encrypted payload, so nothing here can tell them
-- apart, and nothing here should ever be written as though it could
-- (doc/adr/0018-records-on-the-wire.md).
--
-- Note what is absent. No device id -- suppressing its own echo is the
-- client's job, and idempotency is keyed on a client-generated UUID that
-- needs no device qualifier. No timestamp -- ordering comes from seq, and a
-- per-write time is a precise activity timeline that buys the design
-- nothing. No kind discriminator -- that is the whole point.
create table snapshots (
    seq              bigint      not null,
    account_id       uuid        not null references accounts (id) on delete cascade,
    record_id        varchar(64) not null,
    -- Never parsed, validated, indexed or logged. Null only on a tombstone.
    content_json     text,
    deleted          boolean     not null default false,
    -- Makes push retries idempotent: a push whose ack was lost in transit can
    -- be replayed verbatim without duplicating rows or consuming a sequence.
    client_change_id uuid        not null,
    primary key (account_id, seq),
    constraint uq_snapshots_idempotency unique (account_id, client_change_id),
    -- A tombstone carries no content, and content never sits on a deleted row.
    constraint ck_snapshots_tombstone_is_empty
        check (deleted = (content_json is null))
);

-- Covers the keyset scan in pull, the group-by used to find each record's
-- head, and fetch-by-id at bootstrap.
create index idx_snapshots_account_record on snapshots (account_id, record_id, seq);
