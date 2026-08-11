import 'package:drift/drift.dart';

import '../domain/record_kind.dart';

/// Records whose next snapshot has been scheduled but not yet taken.
///
/// `SnapshotQueue` holds a record marked dirty in memory until the debounce
/// window closes (`doc/adr/0016-snapshot-cadence-and-retention.md`), and a
/// process that ends inside that window takes the buffer with it. This table
/// is that buffer written down: a row appears the first time a record is
/// marked dirty and is deleted in the same transaction that writes its queue
/// row, so whatever is left here at the next start is exactly what was lost.
///
/// It holds no content -- the payload is asked of the record's own feature at
/// flush time (`doc/adr/0023-records-route-to-their-domain.md`), which is why
/// a snapshot resumed a launch later still says what the note actually is.
///
/// Three tables sit beside each other and are easy to confuse:
/// this one is what this device still owes *itself* a snapshot of,
/// `RecordSnapshots` is what it owes the server, and
/// `PendingSnapshotPurges` is what it owes the server a delete of.
@DataClassName('ScheduledSnapshotRow')
class ScheduledSnapshots extends Table {
  TextColumn get recordId => text()();

  /// Which handler to ask on resume. Nothing on the row says what the record
  /// holds otherwise, and assembling a note as a labels record would be
  /// silent rather than loud.
  TextColumn get kind => textEnum<RecordKind>()();

  @override
  Set<Column> get primaryKey => {recordId};
}
