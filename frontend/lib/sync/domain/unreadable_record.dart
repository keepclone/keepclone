import 'record_kind.dart';

/// A record this build cannot read, thrown so its version is held rather
/// than skipped or thrown past the cursor
/// (`doc/adr/0024-unapplicable-records-are-quarantined.md`).
///
/// **Only a failure to *read* is one of these.** A handler that cannot make
/// sense of the payload it was handed throws this and its record is
/// quarantined; a failure to *write* — no disk space, a corrupt database —
/// is a broken device rather than a poison record, and propagates so the
/// flush aborts and the next one retries the same record.
///
/// [errorType] is a short constant naming the failure, and it is the whole
/// of what is kept. Nothing derived from the payload may go in it: the
/// detail is meant to be copied into a bug report by the user, and this is
/// a client whose payloads are private notes. Dart makes that easy to get
/// wrong — `FormatException` prints its `source`, and `parseRecordTime`
/// puts the field it choked on into its `message`.
///
/// [kind] is null when the failure happened before anything could say what
/// the record is, which is every failure at the decode boundary and the two
/// envelope failures here.
class UnreadableRecord implements Exception {
  const UnreadableRecord(this.errorType, {this.kind});

  final String errorType;
  final RecordKind? kind;

  @override
  String toString() => 'UnreadableRecord($errorType)';
}

/// The payload is not JSON, or is JSON that is not a record object.
const String malformedPayload = 'malformed-payload';

/// The payload names a kind this build does not know — a record type added
/// by a later release (`doc/adr/0018-records-on-the-wire.md`).
const String unknownKind = 'unknown-kind';

/// The payload is a record of a known kind, and the domain that owns it
/// could not read what it holds.
const String unreadablePayload = 'unreadable-payload';

/// The payload does not declare which generation wrote it, or declares it
/// in a shape that cannot be read: a missing field, a value that is not a
/// generation, or a triple whose bounds contradict each other
/// (`doc/adr/0026-payload-format-versioning.md`).
///
/// Corrupt rather than merely new, and the severity a surface should give
/// it says so: nothing this build could ever be upgraded into would write
/// this, so the hold is a bug to report rather than an update to install.
const String malformedEnvelope = 'malformed-envelope';

/// The payload was written in a generation this build is not cleared to
/// display, so it waits for the app upgrade that can
/// (`doc/adr/0026-payload-format-versioning.md`).
///
/// **Distinct from every other hold on purpose.** This one has a remedy the
/// user can act on -- update this device -- where a corrupt record has only
/// a bug report, and ADR-0024's retry-on-upgrade is exactly what clears it.
const String newerPayloadGeneration = 'newer-payload-generation';

/// The envelope would not open: this device has no key for it yet, or it
/// was sealed by a scheme this build does not implement.
const String undecryptableEnvelope = 'undecryptable-envelope';

/// The record is frozen by an earlier version of it that is still held, so
/// this version waits its turn rather than applying out of order
/// (`doc/adr/0024-unapplicable-records-are-quarantined.md` §3, §4).
const String behindHeldVersion = 'behind-a-held-version';
