import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/sync/domain/record_ids.dart';

void main() {
  test('the settings record id is the same on every device', () {
    // The whole point: a device joining years later computes the id rather
    // than looking it up, so nothing has to be stored and the server is
    // never asked which record is which.
    final first = RecordIds.withPlaceholderMasterKey().settings;
    final second = RecordIds.withPlaceholderMasterKey().settings;

    check(second).equals(first);
  });

  test('a different master key derives a different settings record', () {
    // What makes the placeholder replaceable: swap the key and the id moves
    // with it, which is exactly what key management will do.
    final placeholder = RecordIds.withPlaceholderMasterKey().settings;
    final other = const RecordIds(masterKey: [1, 2, 3]).settings;

    check(other).not((it) => it.equals(placeholder));
  });

  test('a record id fits what the API accepts', () {
    final id = RecordIds.withPlaceholderMasterKey().settings;

    check(id.length).equals(32);
    check(RegExp(r'^[0-9a-f]+$').hasMatch(id)).isTrue();
  });
}
