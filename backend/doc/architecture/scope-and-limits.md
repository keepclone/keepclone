# What is not built yet

The full list is in the root
[`doc/architecture/scope-and-limits.md`](../../../doc/architecture/scope-and-limits.md).
Backend-specific:

- **Live delivery.** Clients poll every five seconds, so cross-device
  latency is bounded by that. WebSocket/SSE for foregrounded clients and
  FCM/APNs to wake backgrounded ones is the known path; "sync must not
  depend on a persistent connection" is a correctness constraint, not a ban
  on using one when it exists.
- **Multi-user collaboration**, and a hosted multi-tenant mode.
