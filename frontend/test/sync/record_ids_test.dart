import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/sync/domain/record_ids.dart';
import 'package:uuid/uuid.dart';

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

    check(id.length).equals(36);
    check(id.length).isLessThan(64);
  });

  test('a derived id is shaped like every other record id', () {
    // Load-bearing, not cosmetic. Notes and labels are all `Uuid().v4()`,
    // so a derived id of any other shape would let a host pick the settings
    // record out of a dump with one `like` query -- defeating the reason
    // ADR-0018 derives the id instead of using a constant.
    final derived = RecordIds.withPlaceholderMasterKey().settings;
    final minted = const Uuid().v4();

    final v4 = RegExp(
      r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}'
      r'-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
    );
    check(v4.hasMatch(minted)).isTrue();
    check(v4.hasMatch(derived)).isTrue();
  });

  test('pinning the version bits still separates different keys', () {
    // The pinned bits are constant across every account, so the entropy
    // that distinguishes accounts has to survive them.
    final a = const RecordIds(masterKey: [1]).settings;
    final b = const RecordIds(masterKey: [2]).settings;

    check(a).not((it) => it.equals(b));
  });
}
