import 'package:drift/drift.dart';

/// Generic local key/value storage, used to persist a generated device id.
@DataClassName('KeyValueRow')
class KeyValueEntries extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  Set<Column> get primaryKey => {key};
}
