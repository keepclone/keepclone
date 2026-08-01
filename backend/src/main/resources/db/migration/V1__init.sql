-- Initial schema for the keepclone sync backend.
--
-- The server is deliberately "blind": it stores, orders, and distributes
-- snapshots without interpreting note content. That is what keeps opt-in
-- end-to-end encryption a client-side concern. The reasoning behind every
-- choice here is in doc/adr/ at the repo root -- start at 0011 (one snapshot
-- per note) and 0012 (what a log row is allowed to record).

create extension if not exists pgcrypto;

create table accounts (
    id            uuid primary key     default gen_random_uuid(),
    email         varchar(320) not null unique,
    password_hash varchar(255) not null,
    created_at    timestamptz  not null default now(),
    -- This account's sequence allocator, bumped only under the account's
    -- advisory lock.
    --
    -- Deliberately not a Postgres sequence: a sequence does not roll back, so
    -- a failed push would burn numbers and leave a hole a client cannot tell
    -- apart from another device's write. A counter rolls back with its
    -- transaction, which keeps allocation contiguous -- and that contiguity
    -- is what makes a client's echo-suppression check exact rather than
    -- merely probable. Per-account rather than global, because one shared
    -- sequence would leak how much everyone else is writing.
    next_seq      bigint       not null default 0
);

create table devices (
    id              uuid primary key    default gen_random_uuid(),
    account_id      uuid        not null references accounts (id) on delete cascade,
    device_id       varchar(64) not null,
    device_name     varchar(255),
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
