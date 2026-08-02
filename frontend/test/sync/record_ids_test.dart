import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/sync/domain/record_ids.dart';
import 'package:uuid/uuid.dart';

import '../support/test_keys.dart';

void main() {
  test('the settings record id is the same on every device', () {
    // The whole point: a device joining years later computes the id rather
    // than looking it up, so nothing has to be stored and the server is
    // never asked which record is which. Same account keys, same id.
    final first = testRecordIds().settings;
    final second = const RecordIds(idKey: testIdKey).settings;

    check(second).equals(first);
  });

  test('a keyring derives the ids of the account it belongs to', () {
    final fromKeyring = RecordIds.forAccount(testKeyring()).settings;

    check(fromKeyring).equals(testRecordIds().settings);
  });

  test('two accounts do not share a settings record id', () {
    // What the placeholder key could not do. Every account now derives its
    // own id, which is what closes the settings-identification gap in
    // `doc/security.md`: the record no longer names itself across accounts.
    final mine = testRecordIds().settings;
    final theirs = const RecordIds(idKey: [1, 2, 3]).settings;

    check(theirs).not((it) => it.equals(mine));
  });

  test('a record id fits what the API accepts', () {
    final id = testRecordIds().settings;

    check(id.length).equals(36);
    check(id.length).isLessThan(64);
  });

  test('a derived id is shaped like every other record id', () {
    // Load-bearing, not cosmetic. Notes and labels are all `Uuid().v4()`,
    // so a derived id of any other shape would let a host pick the settings
    // record out of a dump with one `like` query -- defeating the reason
    // ADR-0018 derives the id instead of using a constant.
    final derived = testRecordIds().settings;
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
    final a = const RecordIds(idKey: [1]).settings;
    final b = const RecordIds(idKey: [2]).settings;

    check(a).not((it) => it.equals(b));
  });
}
