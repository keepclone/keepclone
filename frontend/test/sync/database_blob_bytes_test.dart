import 'dart:typed_data';

import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/sync/data/database_blob_bytes.dart';

const _first =
    '1111111111111111111111111111111111111111111111111111111111111111';
const _second =
    '2222222222222222222222222222222222222222222222222222222222222222';

/// Sixty-four hex characters, and still not an address: a blob address is
/// lowercase, so the same bytes must not be reachable under two names.
const _shouted =
    'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';

/// The contract `BlobBytes` owes, answered out of the database rather than
/// out of a directory. It is the same contract `blob_store_test.dart` puts to
/// `FileBlobBytes`, and it runs here on the VM because nothing in this
/// implementation is a browser's.
void main() {
  late AppDatabase database;
  late DatabaseBlobBytes bytes;

  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
    bytes = DatabaseBlobBytes(database);
  });

  tearDown(() => database.close());

  test('reads back the bytes it was given', () async {
    await bytes.write(_first, const [1, 2, 3]);

    check(await bytes.read(_first)).isNotNull().deepEquals([1, 2, 3]);
  });

  test('reads nothing at an address nothing was written to', () async {
    await bytes.write(_first, const [1, 2, 3]);

    check(await bytes.read(_second)).isNull();
  });

  test('forgets bytes it is asked to remove', () async {
    await bytes.write(_first, const [1, 2, 3]);

    await bytes.remove(_first);

    check(await bytes.read(_first)).isNull();
  });

  test('removing an address it never held is not an error', () async {
    await bytes.remove(_first);

    check(await bytes.read(_first)).isNull();
  });

  test('reads back a sealed blob, which arrives as a typed list', () async {
    // What the store actually hands over is a `Uint8List`, and that one is
    // put in the row as it is rather than copied.
    final sealed = Uint8List.fromList(const [7, 8, 9]);

    await bytes.write(_first, sealed);

    check(await bytes.read(_first)).isNotNull().deepEquals([7, 8, 9]);
  });

  test('a second write at one address replaces the first whole', () async {
    await bytes.write(_first, const [1, 2, 3, 4, 5]);

    await bytes.write(_first, const [9, 9]);

    check(await bytes.read(_first)).isNotNull().deepEquals([9, 9]);
  });

  test('refuses a name that is not an address', () async {
    await check(bytes.read('../keepclone.sqlite')).throws<ArgumentError>();
    await check(bytes.write('nonsense', const [1])).throws<ArgumentError>();
    await check(bytes.remove(_shouted)).throws<ArgumentError>();
  });

  test('signing out takes the bytes with it', () async {
    await bytes.write(_first, const [1, 2, 3]);

    await database.clearAccountData();

    check(await bytes.read(_first)).isNull();
  });
}
