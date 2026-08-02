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
@DataClassName('DeviceNameRow')
class DeviceNames extends Table {
  TextColumn get deviceId => text()();
  TextColumn get name => text()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {deviceId};
}
