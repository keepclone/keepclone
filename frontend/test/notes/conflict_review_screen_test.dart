import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/domain/note_snapshot.dart';
import 'package:keepclone/notes/presentation/conflict_review/conflict_review_screen.dart';
import 'package:keepclone/notes/presentation/note_editor/note_editor_screen.dart';
import 'package:keepclone/notes/presentation/notes_list/notes_list_screen.dart';
import 'package:keepclone/notes/presentation/notes_list/widgets/note_card.dart';
import 'package:keepclone/sync/domain/deleted_record.dart';

import '../support/test_harness.dart';

/// The forked edit a copy is written from: a whole note, as the payload
/// frozen in the outbox would have carried it.
NoteSnapshot _forkedEdit(String title) {
  final now = DateTime.now();
  return NoteSnapshot(
    rank: 'n',
    title: title,
    pinned: false,
    archived: false,
    labelIds: const [],
    createdAt: now,
    updatedAt: now,
    document: null,
  );
}

/// The one copy in the account, read rather than watched.
///
/// A widget test never awaits a drift stream — `watchX().first` deadlocks
/// against the fake clock (`frontend/doc/architecture/testing.md`) — so the
/// copy is found by the column the review derives its marks from.
Future<NoteRow> _theCopy(TestHarness harness) async {
  final rows = await (harness.database.select(
    harness.database.notes,
  )..where((t) => t.copyCause.isNotNull())).get();
  return rows.single;
}

Future<NoteRow> _rowOf(TestHarness harness, String noteId) async =>
    (await (harness.database.select(
      harness.database.notes,
    )..where((t) => t.id.equals(noteId))).getSingle());

/// A note the account already has, and the copy that forked off it.
Future<({String originalId, String copyId})> _aConflict(
  TestHarness harness, {
  String theirs = 'Groceries as they have it',
  String mine = 'Groceries as I have it',
}) async {
  final notes = harness.noteService;
  final original = await notes.createNote();
  await notes.updateTitle(original.id, theirs);
  await notes.keepBoth(original.id, _forkedEdit(mine), basedOn: 'change-1');
  return (originalId: original.id, copyId: (await _theCopy(harness)).id);
}

/// The copy of a note the account deleted while this device was away: the
/// dangling case, and the only kind that is one by construction.
Future<String> _aRestoredEdit(TestHarness harness) async {
  final gone = await harness.noteService.createNote();
  await harness.services.transactor.run(
    () => harness.noteService.resolveDeleted([
      DeletedRecord(
        recordId: gone.id,
        branch: _forkedEdit('written while away').toJson(),
        basedOn: 'change-1',
      ),
    ]),
  );
  return (await _theCopy(harness)).id;
}

Finder _copyMarkers() => find.descendant(
  of: find.byType(NoteCard),
  matching: find.byIcon(Icons.difference_outlined),
);

/// Taps a button that may have been laid out below the fold.
Future<void> _press(WidgetTester tester, String label) async {
  final button = find.text(label);
  await tester.ensureVisible(button);
  await tester.tap(button);
  await tester.pumpAndSettle();
}

void main() {
  group('the marker that leads to a review', () {
    testWithHarness('is on the copy and on the note it forked off', (
      tester,
      harness,
    ) async {
      // Both sides, so the review is reachable from whichever card the user
      // happens to be looking at.
      await _aConflict(harness);

      await tester.pumpWidget(harness.wrap(const NotesListScreen()));
      await tester.pumpAndSettle();

      check(_copyMarkers().evaluate()).length.equals(2);
      final icon = tester.widget<Icon>(_copyMarkers().first);
      check(icon.semanticLabel).isNotNull().contains('edited in two places');
    });

    testWithHarness('is on neither once the conflict is settled', (
      tester,
      harness,
    ) async {
      final conflict = await _aConflict(harness);
      await tester.pumpWidget(harness.wrap(const NotesListScreen()));
      await tester.pumpAndSettle();

      await harness.noteService.keepBothOf(conflict.copyId);
      await tester.pumpAndSettle();

      check(_copyMarkers().evaluate()).isEmpty();
    });

    testWithHarness('goes and comes back with the copy it is derived from', (
      tester,
      harness,
    ) async {
      // Nothing stores the marking, so trashing the copy takes it off both
      // notes and restoring it puts it back on both — which is what makes
      // the trash's undo undo the decision.
      final conflict = await _aConflict(harness);
      await tester.pumpWidget(harness.wrap(const NotesListScreen()));
      await tester.pumpAndSettle();

      await harness.noteService.trash(conflict.copyId);
      await tester.pumpAndSettle();
      check(_copyMarkers().evaluate()).isEmpty();

      await harness.noteService.restore(conflict.copyId);
      await tester.pumpAndSettle();
      check(_copyMarkers().evaluate()).length.equals(2);
    });

    testWithHarness('is on the copy alone when there is no counterpart', (
      tester,
      harness,
    ) async {
      await _aRestoredEdit(harness);

      await tester.pumpWidget(harness.wrap(const NotesListScreen()));
      await tester.pumpAndSettle();

      check(_copyMarkers().evaluate()).length.equals(1);
      final icon = tester.widget<Icon>(_copyMarkers().first);
      check(icon.semanticLabel).isNotNull().contains('deleted on another');
    });

    testWithHarness('takes the tap, and leaves the rest of the card alone', (
      tester,
      harness,
    ) async {
      // The card opens its note everywhere else in this app, so the review
      // gets a control of its own rather than overloading that one.
      await _aConflict(harness);
      await tester.pumpWidget(harness.wrap(const NotesListScreen()));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Groceries as I have it'));
      await tester.pumpAndSettle();

      check(find.byType(NoteEditorScreen).evaluate()).isNotEmpty();
      check(find.byType(ConflictReviewScreen).evaluate()).isEmpty();
    });

    testWithHarness('opens the review, and closes it again when it is done', (
      tester,
      harness,
    ) async {
      await _aConflict(harness);
      await tester.pumpWidget(harness.wrap(const NotesListScreen()));
      await tester.pumpAndSettle();

      await tester.tap(_copyMarkers().first);
      await tester.pumpAndSettle();
      check(find.byType(ConflictReviewScreen).evaluate()).isNotEmpty();

      await _press(tester, 'Keep both');

      // Back where the user was, with nothing left to review.
      check(find.byType(ConflictReviewScreen).evaluate()).isEmpty();
      check(_copyMarkers().evaluate()).isEmpty();
    });
  });

  group('the review of two versions', () {
    testWithHarness('shows both sides, labelled which is whose', (
      tester,
      harness,
    ) async {
      final conflict = await _aConflict(harness);

      await tester.pumpWidget(
        harness.wrap(ConflictReviewScreen(copyId: conflict.copyId)),
      );
      await tester.pumpAndSettle();

      check(find.text('Groceries as I have it').evaluate()).isNotEmpty();
      check(find.text('Groceries as they have it').evaluate()).isNotEmpty();
      check(find.text('Mine').evaluate()).isNotEmpty();
      check(find.text('Theirs').evaluate()).isNotEmpty();
    });

    testWithHarness('offers three outcomes and no way to merge', (
      tester,
      harness,
    ) async {
      final conflict = await _aConflict(harness);

      await tester.pumpWidget(
        harness.wrap(ConflictReviewScreen(copyId: conflict.copyId)),
      );
      await tester.pumpAndSettle();

      check(find.text('Keep both').evaluate()).isNotEmpty();
      check(find.text('Keep mine').evaluate()).isNotEmpty();
      check(find.text('Keep theirs').evaluate()).isNotEmpty();
      check(find.textContaining('Merge').evaluate()).isEmpty();
    });

    testWithHarness('keep both leaves two notes and clears the marking', (
      tester,
      harness,
    ) async {
      final conflict = await _aConflict(harness);
      await tester.pumpWidget(
        harness.wrap(ConflictReviewScreen(copyId: conflict.copyId)),
      );
      await tester.pumpAndSettle();

      await _press(tester, 'Keep both');

      check(await _rowOf(harness, conflict.copyId))
        ..has((r) => r.copyCause, 'copyCause').isNull()
        ..has((r) => r.trashedAt, 'trashedAt').isNull();
      check(
        await _rowOf(harness, conflict.originalId),
      ).has((r) => r.trashedAt, 'trashedAt').isNull();
    });

    testWithHarness('keep theirs trashes the copy, and offers the undo', (
      tester,
      harness,
    ) async {
      final conflict = await _aConflict(harness);
      await tester.pumpWidget(
        harness.wrap(ConflictReviewScreen(copyId: conflict.copyId)),
      );
      await tester.pumpAndSettle();

      await _press(tester, 'Keep theirs');

      check(
        await _rowOf(harness, conflict.copyId),
      ).has((r) => r.trashedAt, 'trashedAt').isNotNull();
      check(
        await _rowOf(harness, conflict.originalId),
      ).has((r) => r.title, 'title').equals('Groceries as they have it');
      check(find.text('Undo').evaluate()).isNotEmpty();
    });

    testWithHarness('trashes the copy without asking anything', (
      tester,
      harness,
    ) async {
      // Keep-one lands on the original, which is the record that owns the
      // shared past, so nothing is destroyed by choosing here — and
      // `doc/adr/0027-fork-detection-and-resolution.md` §5 requires this
      // flow to stay free of modals. What the copy takes with it is said on
      // its card in the trash instead.
      final conflict = await _aConflict(harness);
      await tester.pumpWidget(
        harness.wrap(ConflictReviewScreen(copyId: conflict.copyId)),
      );
      await tester.pumpAndSettle();

      await _press(tester, 'Keep theirs');

      check(find.byType(AlertDialog).evaluate()).isEmpty();
      check(
        await _rowOf(harness, conflict.copyId),
      ).has((r) => r.trashedAt, 'trashedAt').isNotNull();
    });

    testWithHarness('undoing it brings the note and the marking back', (
      tester,
      harness,
    ) async {
      final conflict = await _aConflict(harness);
      await tester.pumpWidget(
        harness.wrap(ConflictReviewScreen(copyId: conflict.copyId)),
      );
      await tester.pumpAndSettle();
      await _press(tester, 'Keep theirs');

      await _press(tester, 'Undo');

      // The undo undoes the decision, not only the trashing: the copy is
      // live again and still says what it is, which is the whole of what
      // the marking is derived from.
      check(await _rowOf(harness, conflict.copyId))
        ..has((r) => r.trashedAt, 'trashedAt').isNull()
        ..has((r) => r.copyCause, 'copyCause').isNotNull();
    });

    testWithHarness('keep mine puts the copy onto the note it forked off', (
      tester,
      harness,
    ) async {
      final conflict = await _aConflict(harness);
      await tester.pumpWidget(
        harness.wrap(ConflictReviewScreen(copyId: conflict.copyId)),
      );
      await tester.pumpAndSettle();
      final before = await _rowOf(harness, conflict.originalId);

      await _press(tester, 'Keep mine');

      // The note that survives is the one that owns the shared history, so
      // nothing of the past is left behind by the choice.
      check(await _rowOf(harness, conflict.originalId))
        ..has((r) => r.title, 'title').equals('Groceries as I have it')
        ..has((r) => r.trashedAt, 'trashedAt').isNull()
        ..has((r) => r.rank, 'rank').equals(before.rank);
      check(
        await _rowOf(harness, conflict.copyId),
      ).has((r) => r.trashedAt, 'trashedAt').isNotNull();
    });
  });

  group('the review of a copy with nothing to compare', () {
    testWithHarness('explains what happened rather than erroring', (
      tester,
      harness,
    ) async {
      final copyId = await _aRestoredEdit(harness);

      await tester.pumpWidget(
        harness.wrap(ConflictReviewScreen(copyId: copyId)),
      );
      await tester.pumpAndSettle();

      check(
        find.textContaining('deleted on another device').evaluate(),
      ).isNotEmpty();
      check(find.text('written while away').evaluate()).isNotEmpty();
      // Nothing to choose between, so nothing is offered.
      check(find.text('Keep mine').evaluate()).isEmpty();
      check(find.text('Keep theirs').evaluate()).isEmpty();
    });

    testWithHarness('clears the marking with one action', (
      tester,
      harness,
    ) async {
      final copyId = await _aRestoredEdit(harness);
      await tester.pumpWidget(
        harness.wrap(ConflictReviewScreen(copyId: copyId)),
      );
      await tester.pumpAndSettle();

      await _press(tester, 'Got it');

      // The note stays: it is the only copy of something the user wrote.
      check(await _rowOf(harness, copyId))
        ..has((r) => r.copyCause, 'copyCause').isNull()
        ..has((r) => r.trashedAt, 'trashedAt').isNull();
    });
  });

  testWithHarness('a conflict settled elsewhere takes the review away', (
    tester,
    harness,
  ) async {
    // Both sides are ordinary synced notes, so the resolution can arrive
    // from another device while this screen is open.
    final conflict = await _aConflict(harness);
    await tester.pumpWidget(
      harness.wrap(ConflictReviewScreen(copyId: conflict.copyId)),
    );
    await tester.pumpAndSettle();
    check(find.text('Keep both').evaluate()).isNotEmpty();

    await harness.noteService.keepBothOf(conflict.copyId);
    await tester.pumpAndSettle();

    check(find.text('Keep both').evaluate()).isEmpty();
  });
}
