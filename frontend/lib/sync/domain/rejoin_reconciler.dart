import 'package:logging/logging.dart';

import '../../core/transactor.dart';
import '../data/sync_repository.dart';
import 'deleted_record.dart';
import 'record_gateway.dart';
import 'record_kind.dart';
import 'record_payload.dart';
import 'sync_transport.dart';
import 'unreadable_record.dart';

/// Drops every local trace of a record the account has deleted.
///
/// Sync's own rows and the owning domain's, in one transaction — the same
/// step a tombstone runs, which is why the reconciler is handed it rather
/// than assembling a second copy of it.
typedef ForgetRecord = Future<void> Function(String recordId);

/// What a device that rejoined its account owes the account, filtered against
/// what the account still has.
///
/// The situation is one device the server signed out — revoked, or idle past
/// the threshold ([ADR-0003](../../../doc/adr/0003-opaque-per-device-tokens.md))
/// — coming back with edits it never delivered. Some of those edits are for
/// notes the account deleted meanwhile, and pushing one under its old id
/// would quietly undo the delete: a purge leaves nothing behind once the
/// tombstone is collected, so nothing would ever correct it
/// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`).
///
/// **A complete re-read of the log is the only thing that can say what still
/// exists**, which is why this runs after one and only after one. A purged
/// record leaves no trace — the versions go with the purge and the tombstone
/// that announced it is collected once every device has passed it, which for
/// a device that was gone means without it — so absence is the whole
/// evidence, and it is evidence only if the log was read whole.
///
/// The rule, then, is a set difference: the records this device knows the
/// account had (`record_heads`) minus the records the re-read delivered. What
/// is left the account has deleted.
///
/// | knows the account had it | the re-read delivered it | what happens        |
/// | ---                      | ---                      | ---                 |
/// | no                       | either                   | nothing; it pushes  |
/// | yes                      | yes                      | nothing; it pushes  |
/// | yes                      | no                       | the domain is asked |
///
/// The third row is the only destructive one, and the two above it are what
/// keep it narrow: a record the account still holds is an ordinary local
/// record, and one this device has never seen there is its own note, created
/// offline and not yet pushed.
///
/// **A deleted record's undelivered edit is the case with something to
/// rescue**, and it rides along rather than being a rule of its own: the
/// branch is handed over with the record, so the domain that owns it can keep
/// what is worth keeping before every trace of the record goes.
class RejoinReconciler {
  RejoinReconciler({
    required SyncRepository syncRepository,
    required RecordGateway recordGateway,
    required Transactor transactor,
    required ForgetRecord forgetRecord,
    Logger? logger,
  }) : _syncRepository = syncRepository,
       _gateway = recordGateway,
       _transactor = transactor,
       _forgetRecord = forgetRecord,
       _logger = logger ?? Logger('RejoinReconciler');

  final SyncRepository _syncRepository;
  final RecordGateway _gateway;
  final Transactor _transactor;
  final ForgetRecord _forgetRecord;
  final Logger _logger;

  /// Reconciles what this device owes against [delivered], the records a
  /// complete re-read of the log just handed back.
  ///
  /// The whole pass is one transaction, so a process ending inside it leaves
  /// the mark standing and the next re-read runs it again — rather than
  /// leaving a copy behind whose original was never dropped, or an original
  /// dropped with nothing holding its edit.
  ///
  /// **Each domain prepares its records before that transaction**, and the
  /// transaction resolves what was prepared. A note seals the pictures of the
  /// copies it restores, which inside would hold the database for as long as
  /// they are large, and after would be too late: forgetting the record is
  /// part of the transaction
  /// (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §4).
  ///
  /// [delivered] must come from a log that drained. Reconciling against a
  /// partial read would call every record the reader had not reached deleted.
  Future<void> run(Set<String> delivered) async {
    final dead = await _prepared(await _deadRecords(delivered));
    await _transactor.run(() async {
      for (final entry in dead.entries) {
        final finished = await _gateway.resolveDeleted(entry.key, entry.value);
        for (final recordId in finished) {
          await _forgetRecord(recordId);
        }
        _logger.info(
          'the account deleted ${entry.value.length} ${entry.key.wireName} '
          'record(s) while this device was signed out; ${finished.length} '
          'settled',
        );
      }
      await _syncRepository.forgetRejoinReconciliation();
    });
  }

  /// [dead] as each owning domain wants it resolved, asked outside any
  /// transaction.
  Future<Map<RecordKind, List<DeletedRecord>>> _prepared(
    Map<RecordKind, List<DeletedRecord>> dead,
  ) async => {
    for (final entry in dead.entries)
      entry.key: await _gateway.prepareDeleted(entry.key, entry.value),
  };

  /// The records the account no longer has, grouped by the kind that owns
  /// them, each carrying whatever this device still owed for it.
  ///
  /// A record with no head is skipped before anything else is asked about it:
  /// nothing deleted a record the account never had, and a note written on
  /// this device while it was signed out is exactly that.
  Future<Map<RecordKind, List<DeletedRecord>>> _deadRecords(
    Set<String> delivered,
  ) async {
    final heads = await _syncRepository.heads();
    final rows = await _syncRepository.outboxRows();
    final owed = _newestPerRecord(rows);

    final dead = <RecordKind, List<DeletedRecord>>{};
    for (final head in heads) {
      if (delivered.contains(head.recordId)) continue;
      final row = owed[head.recordId];
      final record = DeletedRecord(
        recordId: head.recordId,
        basedOn: head.clientChangeId,
        branch: row == null ? null : _payloadOf(row),
      );
      dead.putIfAbsent(head.kind, () => []).add(record);
    }
    return dead;
  }

  /// The branch's newest version, or null when this device cannot read a row
  /// it wrote itself.
  ///
  /// That is a broken database rather than a poison record — the payload was
  /// assembled here — so it is loud, and the record is handed over as though
  /// nothing had been queued for it. There is nothing better available: the
  /// edit is unreadable either way, and the account has deleted the record it
  /// belonged to.
  Map<String, Object?>? _payloadOf(QueuedSnapshot row) {
    try {
      return RecordPayload.decode(row.contentJson).json;
    } on UnreadableRecord catch (error) {
      _logger.severe(
        'the queued version of ${row.recordId} could not be read on the '
        'device that wrote it (${error.errorType}), so the account having '
        'deleted that record cannot be reconciled',
      );
      return null;
    }
  }

  /// The newest queued version of each record in the outbox.
  ///
  /// An offline stretch leaves a chain of versions of one record, and a
  /// snapshot is the whole record — so the last of them says everything the
  /// ones before it do. The rows arrive oldest first, which is what makes
  /// keeping the last one seen the same thing as keeping the newest.
  Map<String, QueuedSnapshot> _newestPerRecord(List<QueuedSnapshot> rows) {
    final newest = <String, QueuedSnapshot>{};
    for (final row in rows) {
      newest[row.recordId] = row;
    }
    return newest;
  }
}
