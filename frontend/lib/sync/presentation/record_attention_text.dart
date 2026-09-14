/// What a held row or a held version says, in the user's terms.
///
/// One place, beside `sync_status_text.dart` and for the same reason: the
/// marker on a note's card, the row on the records screen and the strip in
/// the editor all say the same thing about the same record, and three
/// copies of a sentence is how they come to disagree.
///
/// Nothing here can name note content. Both detail types are constructed so
/// that they have no field which could carry a payload
/// (`doc/adr/0024-unapplicable-records-are-quarantined.md` §9), and that is
/// what makes [reportTextFor] safe to hand a user for a bug report.
///
/// Two functions rather than one overloaded on its argument, because Dart
/// has no overloading: [reasonForRow] is the outbound side and
/// [reasonForVersion] the inbound one.
library;

import '../../core/app_version.dart';
import '../domain/outbox_hold.dart';
import '../domain/quarantined_record.dart';
import '../domain/record_attention.dart';
import '../domain/record_kind.dart';
import '../domain/sync_status.dart';
import '../domain/unreadable_record.dart';

/// What a record is, for a surface that has to name one.
///
/// In presentation rather than on `RecordKind`, whose doc says it is "a
/// name and nothing else": the wire's vocabulary is not the user's.
String kindLabelFor(RecordKind? kind) => switch (kind) {
  RecordKind.note => 'Note',
  RecordKind.labels => 'Labels',
  RecordKind.settings => 'Settings',
  RecordKind.devices => 'Devices',
  null => 'Record of an unknown type',
};

/// Why an edit of the user's has not gone out.
///
/// Exhaustive over the enum, [OutboxHold.frozenByOwningDomain] included —
/// which only the editor renders, because the records screen filters that
/// row out. It is here so the branch exists and is tested rather than
/// falling into somebody's default.
String reasonForRow(OutboxHoldDetail row) => switch (row.hold) {
  OutboxHold.conflict =>
    'This change is waiting behind a newer version of the record. It goes '
        'out once the two are reconciled.',
  OutboxHold.rejectedPermanently => _refusalFor(row.errorType),
  OutboxHold.frozenByQuarantine =>
    'This change is waiting for a version of this record that this app '
        'could not read.',
  OutboxHold.frozenByOwningDomain =>
    'This change goes out when you finish editing this note.',
  OutboxHold.needsANewerWriter =>
    'This record was written by a newer version of the app. Update this '
        'app to edit it.',
};

/// The server's own reason, when it named one.
///
/// A refusal that names no row is the batch being refused whole, which says
/// nothing about this change in particular — so it is worded as what it is
/// rather than as "your change was rejected"
/// (`doc/adr/0028-outbox-gate.md`).
String _refusalFor(String? errorType) {
  if (errorType == refusedWholeRequest) {
    return 'The server refused the whole batch this change was in.';
  }
  if (errorType == null) return 'The server would not accept this change.';
  return 'The server would not accept this change. Reason: $errorType.';
}

/// Why a version of the account's has not been applied here.
///
/// The error types are constants rather than an enum
/// (`unreadable_record.dart`), so this ends in a fallback. It names the
/// code rather than guessing: a build meeting a constant a later release
/// writes should say what it saw, not invent a remedy for it.
String reasonForVersion(QuarantineDetail version) =>
    switch (version.errorType) {
      // ADR-0026 §2's own sentence, which its cost section says is owed to a
      // record on the hold rung.
      newerPayloadGeneration =>
        'This record has data from a newer app version. It is preserved and '
            'needs an update to be shown.',
      unknownKind =>
        'This is a kind of record this app version does not know. Update the '
            'app to see it.',
      undecryptableEnvelope =>
        'This device does not have the key for this version yet. It applies '
            'once the key arrives.',
      behindHeldVersion => 'Waiting for an earlier version of the same record.',
      malformedEnvelope =>
        'This version does not say what format it is in. It looks corrupt — '
            'please report it.',
      malformedPayload =>
        'This version could not be read at all. It looks corrupt — please '
            'report it.',
      unreadablePayload =>
        'This app could not make sense of this version. Please report it.',
      final other => 'This version could not be applied. Reason: $other.',
    };

/// What a record with a newer row waiting behind a held one is told.
///
/// In words rather than as a discard button, deliberately: the engine
/// already drops a held row the moment a newer version of the record is
/// delivered (`doc/adr/0028-outbox-gate.md` §5), and a discard the user
/// could press could only cancel an undelivered edit while the shell went
/// quiet over a stale copy on the server.
const String supersededSentence =
    'A newer version of this record is waiting too. It replaces the older '
    'changes here once it reaches the server.';

/// What a note's own editor says about its record, line by line, or empty
/// when it has nothing to say.
///
/// The one surface that reports [OutboxHold.frozenByOwningDomain], because
/// it is the one place that hold is actionable: the user closes the note
/// and the edit goes out. Everything else filters it out as the non-fault
/// it is.
///
/// A frozen record says whose version is on screen, which is
/// `doc/adr/0024-unapplicable-records-are-quarantined.md`'s "What the user
/// sees": what is shown is this device's own last state, not the version it
/// could not read.
List<String> editorNoticeFor(RecordAttention record) {
  if (!record.isFrozen) {
    return [for (final row in record.held) reasonForRow(row)];
  }
  return [
    _frozenReasonFor(record),
    seeingThisDevicesVersion,
    if (record.hasWaitingEdit) waitingEditSentence,
  ];
}

/// One sentence per record needing attention, keyed by record id.
///
/// For the surfaces that show one record at a time rather than a list of
/// them. A note's card marks itself from this, so notes' presentation never
/// has to know what a `RecordAttention` is.
///
/// Built from [recordsNeedingAttention], so a note whose version its own
/// domain is holding gets no marker: nothing is wrong with it.
Map<String, String> attentionMessagesFor(SyncStatus status) {
  final records = recordsNeedingAttention(status);
  return {for (final record in records) record.recordId: _headlineFor(record)};
}

/// One sentence per record with an edit a full account has no room for,
/// keyed by record id, or none while the account has room.
///
/// **A quieter mark than [attentionMessagesFor]'s, and it yields to it.**
/// Nothing is wrong with the record, and a card has one marker slot: a
/// record that is also held keeps the held marker, which says more.
Map<String, String> waitingMessagesFor(SyncStatus status) {
  if (status.waitingRecordIds.isEmpty) return const {};
  final attention = attentionMessagesFor(status);
  return {
    for (final recordId in status.waitingRecordIds)
      if (!attention.containsKey(recordId)) recordId: waitingForSpaceSentence,
  };
}

/// What a card waiting on a full account says.
const String waitingForSpaceSentence =
    'Not synced: your account is out of storage.';

/// What the sync screen says of a record holding [count] pictures the server
/// refused as too large.
///
/// The remedy is on the record, where Delete is: the server's per-blob limit
/// is its administrator's, and nothing on this device changes it.
String tooLargeSentenceFor(int count) => count == 1
    ? '1 picture is too large for this server. Delete it from its note.'
    : '$count pictures are too large for this server. Delete them from '
          'their note.';

/// What is on screen when a record may not be written from here.
const String seeingThisDevicesVersion =
    "You are seeing this device's own last version of this note.";

/// What a held row costs, said where the record is rather than in a list.
const String waitingEditSentence =
    'Your last change to it is waiting to be sent.';

/// The one sentence a marker or a tooltip has room for.
String _headlineFor(RecordAttention record) {
  if (record.isFrozen) return _frozenReasonFor(record);
  final rows = record.held;
  if (rows.isNotEmpty) return reasonForRow(rows.first);
  final versions = record.quarantined;
  if (versions.isNotEmpty) return reasonForVersion(versions.first);
  // Unreachable: a record with neither a held row nor a held version is not
  // one of these. Said rather than thrown, because a marker is not worth
  // failing a frame over.
  return 'Something about this record is outstanding.';
}

/// Why this device may not write the record.
///
/// The inbound side first: a version this device could not read is the
/// concrete thing to say, where the ladder's read-only rung is what is left
/// when nothing is quarantined.
String _frozenReasonFor(RecordAttention record) {
  final versions = record.quarantined;
  if (versions.isNotEmpty) return reasonForVersion(versions.first);
  for (final row in record.held) {
    if (row.hold == OutboxHold.needsANewerWriter) return reasonForRow(row);
  }
  // Unreachable while `isFrozen` means one of those two.
  return 'This record cannot be written from this device right now.';
}

/// The record's whole trouble, as something to paste into a bug report.
///
/// This is a self-hosted app whose users report their own bugs, so the
/// detail is meant to be copied. It is payload-free by construction rather
/// than by care: it is composed of the two reportable types' own
/// `toString()`s, and neither has a field that could hold note content
/// (`doc/adr/0024-unapplicable-records-are-quarantined.md` §9).
String reportTextFor(RecordAttention record) {
  final lines = <String>[
    'keepclone $appVersion',
    'record ${record.recordId} (${kindLabelFor(record.kind)})',
    for (final row in record.held) row.toString(),
    for (final version in record.quarantined) version.toString(),
  ];
  return lines.join('\n');
}
