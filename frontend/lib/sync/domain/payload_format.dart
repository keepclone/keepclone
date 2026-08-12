import 'unreadable_record.dart';

/// The payload generation this build writes, and the newest it can read.
///
/// **One integer for the whole payload contract**, not one per kind and not
/// the app version (`doc/adr/0026-payload-format-versioning.md`). Most
/// releases change no payload shape, and stamping the app version would make
/// every release look like a break and hold records needlessly.
///
/// It is bumped only by a change that breaks decoding; an additive field
/// rides the round-trip rule instead. A bump is recorded here, in ADR-0026
/// and in `doc/architecture.md`'s wire section, and it is forever: decoders
/// for older generations are never deleted, because retained history keeps
/// every generation reachable
/// (`doc/adr/0016-snapshot-cadence-and-retention.md`).
const int payloadGeneration = 1;

/// Where a payload declares the generation it was written in.
const String formatKey = 'format';

/// Where a payload declares the oldest generation that may display it.
const String minReadKey = 'min_read';

/// Where a payload declares the oldest generation that may edit and re-push
/// it.
const String minWriteKey = 'min_write';

/// Every key the envelope owns, which is every key no domain may claim.
///
/// Read by the round-trip rule: a field a domain does not understand is
/// carried through an edit, and sync's own bookkeeping must not be carried
/// as if it were one — the stamp is rewritten on every assembly and the
/// parent is recomputed.
const Set<String> envelopeKeys = {
  'kind',
  formatKey,
  minReadKey,
  minWriteKey,
  'parent_change_id',
};

/// How a reader may treat a record, given what its writer declared.
///
/// The four rungs of `doc/adr/0026-payload-format-versioning.md`, in
/// descending order of what this build may do with the record.
enum ReaderRung {
  /// This build wrote this generation or a later one: apply it, and write
  /// the current format on the next edit.
  native,

  /// Older than the writer, but cleared to edit it: apply it, and carry the
  /// fields it holds that this build does not understand.
  edit,

  /// Cleared to display it and not to change it: apply it, and hold its
  /// queued rows back until an upgrade clears the writer's bar.
  readOnly,

  /// Not cleared to display it: quarantine it and wait for the upgrade
  /// (`doc/adr/0024-unapplicable-records-are-quarantined.md`).
  hold,
}

/// What a payload's envelope declares about its own format.
///
/// A writer can only declare *backward* bounds — the future is unknowable at
/// write time — so the three fields say which older readers it is safe for
/// and never which newer ones. Required from the first release, which is why
/// there is no absent-field generation to grandfather: a payload without them
/// is malformed and is held rather than guessed at.
class PayloadFormat {
  const PayloadFormat({
    required this.format,
    required this.minRead,
    required this.minWrite,
  });

  /// The generation this payload was written in.
  final int format;

  /// The oldest generation that can safely display it.
  final int minRead;

  /// The oldest generation that can safely edit it and push the result.
  ///
  /// Raised by a writer whose new field couples to known fields such that
  /// carrying it through blindly could corrupt the record. Only the writer
  /// can know that, which is why it is a declaration on the record rather
  /// than a rule in the reader.
  final int minWrite;

  /// The stamp this build puts on everything it writes.
  ///
  /// All three are [payloadGeneration] and will stay equal until a bump: a
  /// generation that has never changed shape is safe for every reader that
  /// exists.
  static const PayloadFormat current = PayloadFormat(
    format: payloadGeneration,
    minRead: payloadGeneration,
    minWrite: payloadGeneration,
  );

  Map<String, Object?> toJson() => {
    formatKey: format,
    minReadKey: minRead,
    minWriteKey: minWrite,
  };

  /// Reads the envelope out of a decoded payload.
  ///
  /// Throws [UnreadableRecord] with [malformedEnvelope] when a field is
  /// absent, is not an integer, is below the first generation, or when the
  /// three are out of order. **Fail closed:** there is no default and no
  /// inference, because "absent" would otherwise stay ambiguous forever
  /// (`doc/adr/0026-payload-format-versioning.md`).
  ///
  /// Nothing derived from the payload reaches the exception: what is kept
  /// about a held version is meant to be pasted into a bug report, and this
  /// is a client whose payloads are private notes.
  static PayloadFormat fromJson(Map<String, Object?> json) {
    final format = _requireGeneration(json[formatKey]);
    final minRead = _requireGeneration(json[minReadKey]);
    final minWrite = _requireGeneration(json[minWriteKey]);
    if (minRead > minWrite || minWrite > format) {
      throw const UnreadableRecord(malformedEnvelope);
    }
    return PayloadFormat(format: format, minRead: minRead, minWrite: minWrite);
  }

  /// Which rung a reader supporting [supportedGeneration] lands on.
  ///
  /// **The whole ladder, in one place.** The comparison is generic — it is
  /// the same three numbers whatever the record holds — while the decoders
  /// it gates belong to the domain that owns the kind
  /// (`doc/adr/0026-payload-format-versioning.md` §5).
  ReaderRung rungFor(int supportedGeneration) {
    if (supportedGeneration >= format) return ReaderRung.native;
    if (supportedGeneration >= minWrite) return ReaderRung.edit;
    if (supportedGeneration >= minRead) return ReaderRung.readOnly;
    return ReaderRung.hold;
  }

  @override
  String toString() =>
      'PayloadFormat(format: $format, minRead: $minRead, minWrite: $minWrite)';

  static int _requireGeneration(Object? value) {
    if (value is! int || value < 1) {
      throw const UnreadableRecord(malformedEnvelope);
    }
    return value;
  }
}
