import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';

import 'status_fixture.dart';

void main() {
  test('notes waiting for room are reported queued and undelivered, as '
      'the core derives them', () {
    final status = aStatus(
      accountState: AccountState.full,
      notesWaitingForRoom: const ['note-1', 'note-2'],
    );

    check(status.queued).equals(2);
    check(status.hasUndeliveredWork).isTrue();
  });

  test('more rows than waiting notes are kept as set', () {
    final status = aStatus(
      accountState: AccountState.full,
      queued: 5,
      notesWaitingForRoom: const ['note-1'],
    );

    check(status.queued).equals(5);
  });

  group('a status the core never answers stops the test', () {
    test('notes waiting for room on an account that is not full', () {
      check(
        () => aStatus(notesWaitingForRoom: const ['note-1']),
      ).throws<AssertionError>();
    });

    test('fewer rows queued than notes waiting for room', () {
      check(
        () => aStatus(
          accountState: AccountState.full,
          queued: 1,
          notesWaitingForRoom: const ['note-1', 'note-2'],
        ),
      ).throws<AssertionError>();
    });

    test('the flag clear while rows are queued', () {
      check(
        () => aStatus(queued: 1, hasUndeliveredWork: false),
      ).throws<AssertionError>();
    });

    test('the flag clear while pictures are owed', () {
      check(
        () => aStatus(
          notesWithPicturesOwed: const ['note-1'],
          hasUndeliveredWork: false,
        ),
      ).throws<AssertionError>();
    });
  });

  test('an empty body is a line with no spans, as the core answers it', () {
    check(aNote(body: '').lines.single.spans).isEmpty();
  });
}
