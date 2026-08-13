import 'package:drift/drift.dart';

/// Notes the user has asked to be rid of now, rather than at the end of
/// their time in the trash
/// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`).
///
/// A ledger of purges waiting to be asked for, which is what makes it a
/// table of its own rather than a column on `notes`: `NoteRepository.replace`
/// writes the whole row from an arriving snapshot, so a version another
/// device pushed for a requested note would silently clear the column and
/// lose the request. Nothing overwrites a row here.
///
/// **Device-local, and never pushed.** What is shared is the purge itself --
/// the same `DELETE /sync/records/{id}` and the same tombstone the retention
/// window produces. Pushing the *request* would mean a snapshot of a note
/// whose content says to destroy it, and it would buy nothing: a device too
/// offline to issue the delete is too offline to push anything.
///
/// A row survives until the purge lands, which is what leaves the request
/// owed rather than lost when the device is offline. It goes with the note in
/// `NoteRepository.forget`.
@DataClassName('NotePurgeRequestRow')
class NotePurgeRequests extends Table {
  TextColumn get recordId => text()();

  @override
  Set<Column> get primaryKey => {recordId};
}
