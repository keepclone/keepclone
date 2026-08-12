import 'package:drift/drift.dart';

import '../../database/app_database.dart';
import '../domain/quarantined_record.dart';
import '../domain/record_kind.dart';

/// The `quarantined_records` table: versions this device pulled and could
/// not apply (`doc/adr/0024-unapplicable-records-are-quarantined.md`).
///
/// Rows and queries only. *When* a version is held, what releases it and
/// what a hold costs the user are decided above this -- in `SyncEngine` for
/// the ledger's own rules, and in the domain that owns the record for what
/// it means.
class QuarantineRepository {
  QuarantineRepository(this._db);

  final AppDatabase _db;

  /// Holds one version, replacing whatever was held for the same `seq`.
  ///
  /// Replacing rather than refusing, because the same version is held again
  /// by every retry that fails: an envelope that would not open on one pass
  /// may open on the next and then fail to apply, and the newest verdict --
  /// with the build that reached it -- is the true one.
  Future<void> hold({
    required int seq,
    required String recordId,
    required RecordKind? kind,
    required String clientChangeId,
    required String envelope,
    required String errorType,
    required String failedInAppVersion,
  }) async {
    await _db
        .into(_db.quarantinedRecords)
        .insertOnConflictUpdate(
          QuarantinedRecordsCompanion.insert(
            seq: Value(seq),
            recordId: recordId,
            kind: Value(kind),
            clientChangeId: clientChangeId,
            envelope: envelope,
            errorType: errorType,
            failedInAppVersion: failedInAppVersion,
          ),
        );
  }

  /// Every record with something held, which is every record that is frozen
  /// in both directions.
  ///
  /// One query per flush rather than one per row: the answer is a property
  /// of the ledger, and the caller checks it against a whole page.
  Future<Set<String>> heldRecordIds() async {
    final recordId = _db.quarantinedRecords.recordId;
    final rows =
        await (_db.selectOnly(_db.quarantinedRecords)
              ..addColumns([recordId])
              ..groupBy([recordId]))
            .get();
    return rows.map((row) => row.read(recordId)!).toSet();
  }

  /// Everything held, oldest version first.
  ///
  /// The order is the replay order, and it is per record what matters: a
  /// record's versions have to go back in the order they were written, or a
  /// merged kind replays an older set over a newer one.
  Future<List<QuarantinedRecord>> heldInSeqOrder() async {
    final rows = await (_db.select(
      _db.quarantinedRecords,
    )..orderBy([(t) => OrderingTerm.asc(t.seq)])).get();
    return rows.map(_toQuarantinedRecord).toList(growable: false);
  }

  /// Forgets a version that has finally been applied.
  Future<void> release(int seq) async {
    await (_db.delete(
      _db.quarantinedRecords,
    )..where((t) => t.seq.equals(seq))).go();
  }

  /// Forgets everything held for a record the account has deleted.
  ///
  /// Called in the transaction that drops sync's other rows for it: a held
  /// version outliving its record would freeze a record that no longer
  /// exists, and nothing would ever release it.
  Future<void> forgetRecord(String recordId) async {
    await (_db.delete(
      _db.quarantinedRecords,
    )..where((t) => t.recordId.equals(recordId))).go();
  }

  /// How many versions are held. A quarantine nobody can see is a skip with
  /// extra steps.
  Future<int> depth() async {
    final count = _db.quarantinedRecords.seq.count();
    return (_db.selectOnly(
      _db.quarantinedRecords,
    )..addColumns([count])).map((row) => row.read(count) ?? 0).getSingle();
  }

  /// What is held, in a shape that cannot carry a payload.
  Future<List<QuarantineDetail>> details() async {
    final held = await heldInSeqOrder();
    return held.map((record) => record.detail).toList(growable: false);
  }

  QuarantinedRecord _toQuarantinedRecord(QuarantinedRecordRow row) =>
      QuarantinedRecord(
        seq: row.seq,
        recordId: row.recordId,
        kind: row.kind,
        clientChangeId: row.clientChangeId,
        envelope: row.envelope,
        errorType: row.errorType,
        failedInAppVersion: row.failedInAppVersion,
      );
}
