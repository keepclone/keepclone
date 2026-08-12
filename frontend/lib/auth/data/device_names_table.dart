import 'package:drift/drift.dart';

/// What each of the account's devices is called.
///
/// Names are not a server column. "Work laptop" names an employer, which is
/// personal data on a server that deliberately holds none
/// (`doc/adr/0019-api-keys-not-passwords.md`), so they sync as a record like
/// notes and labels do.
///
/// [deviceId] is the installation id the client generates and sends when it
/// enrols, which is what joins a name here to a row the server returns.
///
/// [updatedAt] is load-bearing rather than informational: two devices renaming
/// while offline are merged per entry by whichever is newer.
/// [payloadGeneration] is stored rather than derived because it belongs to
/// the *other* device: this one re-assembles the whole record from these
/// rows, so a sibling's generation that was not kept is a sibling's
/// generation that is dropped on the next rename
/// (`doc/adr/0026-payload-format-versioning.md` §6). This device's own entry
/// is stamped at assembly instead, so an upgrade announces itself without
/// anything having to be renamed.
@DataClassName('DeviceNameRow')
class DeviceNames extends Table {
  TextColumn get deviceId => text()();
  TextColumn get name => text()();
  DateTimeColumn get updatedAt => dateTime()();

  /// Null for an entry written by a build that predates the field.
  IntColumn get payloadGeneration => integer().nullable()();

  @override
  Set<Column> get primaryKey => {deviceId};
}
