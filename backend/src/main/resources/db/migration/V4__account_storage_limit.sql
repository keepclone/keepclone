-- How much an account may hold, where something has said
-- (doc/adr/0035-an-accounts-storage-is-bounded.md).
--
-- Both nullable, and null is the ordinary state. An account with no limit of
-- its own, or one whose `storage_limit_until` has passed, is bounded by the
-- deployment's `keepclone.account.storage.default-bytes` -- and that is
-- absent unless an operator sets it, because a self-hosted box on a private
-- network is bounded by its own disk. A limit is therefore a fact somebody
-- wrote on purpose, never a default this schema invents.
--
-- Nothing in the application writes either column. An operator may, by hand;
-- a hosted deployment's entitlements will
-- (doc/adr/0036-a-hosted-plan-is-a-blind-signed-entitlement.md). Neither is
-- personal data: a byte count and an expiry say what an account may store,
-- not who holds it.
--
-- `storage_limit_until` is a point in time rather than a duration, so an
-- entitlement that lapses needs no job to lapse it: the check compares it
-- with the clock each time it runs.
--
-- The check refuses a negative limit rather than reading one as "unlimited",
-- which is what null already means; a typo there would otherwise refuse every
-- write the account makes, and say only that it is full.
alter table accounts
    add column storage_limit_bytes bigint
        check (storage_limit_bytes >= 0),
    add column storage_limit_until timestamptz;
