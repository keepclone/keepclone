import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/notes/pictures/blob_image.dart';
import 'package:logging/logging.dart';

List<LogRecord> _recorded() {
  final records = <LogRecord>[];
  final listening = Logger.root.onRecord.listen(records.add);
  addTearDown(listening.cancel);
  return records;
}

void main() {
  test('a picture that will never be shown is logged as severe', () {
    final records = _recorded();

    reportBroken(const CoreRefused(Failure.blobDeleted(hash: 'p1')));

    final record = records.single;
    check(record.loggerName).equals('BlobImage');
    check(record.level).equals(Level.SEVERE);
    check(record.message).equals('CoreRefused(Failure.blobDeleted(hash: p1))');
  });

  test('a picture that may still arrive logs nothing', () {
    final records = _recorded();

    reportBroken(const CoreRefused(Failure.blobNotYetStored(hash: 'p1')));

    check(records).isEmpty();
  });
}
