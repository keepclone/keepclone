# ADR-0004: Registration is open

- **Status:** Accepted
- **Decided:** 2026-07-30

Anyone who can reach the API can create an account.

## Why

The deployment target is a private network (LAN or WireGuard), where
reachability is the real gate. Admin-provisioning adds an operational step
to a single-user install for security the network perimeter already
provides.

## To change

Required before any public deployment. Noted in
[`backend/README.md`](../../backend/README.md).
