import 'record_kind.dart';

/// A held version, as the retry needs it
/// (`doc/adr/0024-unapplicable-records-are-quarantined.md`).
///
/// Carries the sealed payload, so it stays inside the sync layer. What
/// leaves it for a screen or a report is [detail], which has no payload to
/// leak.
class QuarantinedRecord {
  const QuarantinedRecord({
    required this.seq,
    required this.recordId,
    required this.kind,
    required this.clientChangeId,
    required this.envelope,
    required this.errorType,
    required this.failedInAppVersion,
  });

  final int seq;
  final String recordId;
  final RecordKind? kind;
  final String clientChangeId;
  final String envelope;
  final String errorType;
  final String failedInAppVersion;

  QuarantineDetail get detail => QuarantineDetail(
    seq: seq,
    recordId: recordId,
    kind: kind,
    errorType: errorType,
    failedInAppVersion: failedInAppVersion,
  );
}

/// What a held version may be *said* about.
///
/// A separate type from [QuarantinedRecord] rather than a method on it,
/// because the rule "the report never contains the payload" is worth
/// holding by construction: this class has no field that could carry one.
/// The user is meant to copy this into a bug report, and this is a client
/// whose payloads are private notes
/// (`doc/adr/0024-unapplicable-records-are-quarantined.md` §9).
class QuarantineDetail {
  const QuarantineDetail({
    required this.seq,
    required this.recordId,
    required this.kind,
    required this.errorType,
    required this.failedInAppVersion,
  });

  final int seq;
  final String recordId;
  final RecordKind? kind;
  final String errorType;
  final String failedInAppVersion;

  /// By value, for the reason `OutboxHoldDetail`'s is: these ride on
  /// `SyncStatus`, and a status that compares by identity would rebuild
  /// every surface on every five-second republish.
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is QuarantineDetail &&
          other.seq == seq &&
          other.recordId == recordId &&
          other.kind == kind &&
          other.errorType == errorType &&
          other.failedInAppVersion == failedInAppVersion;

  @override
  int get hashCode =>
      Object.hash(seq, recordId, kind, errorType, failedInAppVersion);

  @override
  String toString() =>
      'record $recordId version $seq '
      '(${kind?.wireName ?? 'kind unknown'}): $errorType, '
      'in app version $failedInAppVersion';
}
