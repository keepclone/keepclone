import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/sync/domain/outbox_hold.dart';
import 'package:keepclone/sync/domain/quarantined_record.dart';
import 'package:keepclone/sync/domain/record_attention.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import 'package:keepclone/sync/domain/unreadable_record.dart';
import 'package:keepclone/sync/presentation/record_attention_text.dart';

/// Every error type a version can be held under (`unreadable_record.dart`),
/// so a constant added later fails this list rather than reaching a user as
/// a fallback sentence.
const everyErrorType = [
  malformedPayload,
  unknownKind,
  unreadablePayload,
  malformedEnvelope,
  newerPayloadGeneration,
  undecryptableEnvelope,
  behindHeldVersion,
];

OutboxHoldDetail heldRow(OutboxHold hold, {String? errorType}) =>
    OutboxHoldDetail(
      recordId: 'note-1',
      kind: RecordKind.note,
      hold: hold,
      errorType: errorType,
    );

QuarantineDetail quarantinedVersion(String errorType) => QuarantineDetail(
  seq: 7,
  recordId: 'note-1',
  kind: RecordKind.note,
  errorType: errorType,
  failedInAppVersion: '1.0.0',
);

void main() {
  group('naming the record', () {
    test('each kind has a word of its own', () {
      check(kindLabelFor(RecordKind.note)).equals('Note');
      check(kindLabelFor(RecordKind.labels)).equals('Labels');
      check(kindLabelFor(RecordKind.settings)).equals('Settings');
      check(kindLabelFor(RecordKind.devices)).equals('Devices');
    });

    test('a version that failed before it could say is named as one', () {
      check(kindLabelFor(null)).equals('Record of an unknown type');
    });
  });

  group('why a change has not gone out', () {
    test('every hold is said, and each says something different', () {
      final sentences = OutboxHold.values.map(
        (hold) => reasonForRow(heldRow(hold)),
      );

      check(sentences.toSet()).length.equals(OutboxHold.values.length);
      for (final sentence in sentences) {
        check(sentence).isNotEmpty();
      }
    });

    test('a fork says what it is waiting for', () {
      check(reasonForRow(heldRow(OutboxHold.conflict))).equals(
        'This change is waiting behind a newer version of the record. It '
        'goes out once the two are reconciled.',
      );
    });

    test('a refusal carries the code the server gave', () {
      final row = heldRow(
        OutboxHold.rejectedPermanently,
        errorType: 'content_too_large',
      );

      check(reasonForRow(row)).equals(
        'The server would not accept this change. Reason: content_too_large.',
      );
    });

    test('a refusal that named no row blames the batch, not the change', () {
      final row = heldRow(
        OutboxHold.rejectedPermanently,
        errorType: refusedWholeRequest,
      );

      check(reasonForRow(row)) //
          .equals('The server refused the whole batch this change was in.');
    });

    test('a refusal with no code at all still says what happened', () {
      check(reasonForRow(heldRow(OutboxHold.rejectedPermanently))) //
          .equals('The server would not accept this change.');
    });

    test('a record needing a newer app names that remedy', () {
      check(reasonForRow(heldRow(OutboxHold.needsANewerWriter))).equals(
        'This record was written by a newer version of the app. Update this '
        'app to edit it.',
      );
    });

    test('the hold that is not a fault reads like one that is not', () {
      // Rendered only by the editor — the records screen filters this row
      // out — and worded as what it is: the user is typing.
      check(reasonForRow(heldRow(OutboxHold.frozenByOwningDomain))) //
          .equals('This change goes out when you finish editing this note.');
    });
  });

  group('why a version has not been applied', () {
    test('every error type is said, and each says something different', () {
      final sentences = everyErrorType.map(
        (errorType) => reasonForVersion(quarantinedVersion(errorType)),
      );

      check(sentences.toSet()).length.equals(everyErrorType.length);
    });

    test('a newer generation gets ADR-0026 §2\'s own sentence', () {
      final version = quarantinedVersion(newerPayloadGeneration);

      check(reasonForVersion(version)).equals(
        'This record has data from a newer app version. It is preserved and '
        'needs an update to be shown.',
      );
    });

    test('an update and a bug report are told apart', () {
      final needsAnUpdate = reasonForVersion(quarantinedVersion(unknownKind));
      final needsAReport = reasonForVersion(
        quarantinedVersion(malformedPayload),
      );

      check(needsAnUpdate).contains('Update the app');
      check(needsAReport).contains('report it');
    });

    test('a key that has not arrived says it will', () {
      check(reasonForVersion(quarantinedVersion(undecryptableEnvelope))).equals(
        'This device does not have the key for this version yet. It applies '
        'once the key arrives.',
      );
    });

    test('a code from a later release is named rather than guessed at', () {
      check(reasonForVersion(quarantinedVersion('invented-later'))) //
          .equals('This version could not be applied. Reason: invented-later.');
    });
  });

  group('pictures too large for the server', () {
    test('are counted in the sentence, and the remedy is on the note', () {
      check(tooLargeSentenceFor(1)).equals(
        '1 picture is too large for this server. Delete it from its note.',
      );
      check(tooLargeSentenceFor(3)).equals(
        '3 pictures are too large for this server. Delete them from their '
        'note.',
      );
    });
  });

  group('the report', () {
    test('names the record, the build and every reason', () {
      final record = RecordAttention(
        recordId: 'note-1',
        kind: RecordKind.note,
        held: [
          heldRow(
            OutboxHold.rejectedPermanently,
            errorType: 'content_too_large',
          ),
        ],
        quarantined: [quarantinedVersion(undecryptableEnvelope)],
      );

      final report = reportTextFor(record);

      check(report).contains('note-1');
      check(report).contains('Note');
      check(report).contains('content_too_large');
      check(report).contains(undecryptableEnvelope);
      check(report).contains('1.0.0');
    });

    test('and never the note, under any hold or any error type', () {
      // Payload-freedom is by construction — neither detail type has a
      // field that could carry one — and this is what keeps it that way
      // (`doc/adr/0024-unapplicable-records-are-quarantined.md` §9). The
      // fixture is a note body worth not leaking into a bug report.
      const body = 'the combination is 1234 and the spare key is under the mat';
      final record = RecordAttention(
        recordId: 'note-1',
        kind: RecordKind.note,
        held: OutboxHold.values.map(heldRow).toList(),
        quarantined: everyErrorType.map(quarantinedVersion).toList(),
      );

      final report = reportTextFor(record);

      check(report).not((it) => it.contains(body));
      check(report).not((it) => it.contains('combination'));
      // The rows are all there — the report is not empty by accident.
      check(report.split('\n')) //
          .length
          .equals(2 + OutboxHold.values.length + everyErrorType.length);
    });
  });
}
