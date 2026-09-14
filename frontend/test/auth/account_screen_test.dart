import 'dart:async';
import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:keepclone/auth/domain/account_data_writer.dart';
import 'package:keepclone/auth/domain/key_material.dart';
import 'package:keepclone/auth/presentation/account_screen.dart';
import 'package:keepclone/auth/presentation/passphrase_screen.dart';
import 'package:keepclone/notes/data/held_note_version_repository.dart';
import 'package:keepclone/notes/domain/editor_session.dart';
import 'package:keepclone/notes/domain/note_attachment.dart';
import 'package:keepclone/notes/domain/note_service.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import 'package:keepclone/sync/domain/unreadable_record.dart';
import 'package:logging/logging.dart';

import '../support/test_auth.dart';
import '../support/test_harness.dart';

/// `app.dart`'s adapter for notes, over the service rather than the module.
class _NotesWriter implements AccountDataWriter {
  const _NotesWriter(this._notes);

  final NoteService _notes;

  @override
  Future<void> settle() => _notes.settleSessions();

  @override
  Future<void> stop() => _notes.stopWriting();

  @override
  Future<void> resume() async => _notes.resumeWriting();
}

/// A writer that fails where the test says, and says whether it was
/// stopped.
class _FailingWriter implements AccountDataWriter {
  _FailingWriter({this.settleFails = false, this.stopFails = false});

  final bool settleFails;
  final bool stopFails;
  bool stopped = false;

  @override
  Future<void> settle() async {
    if (settleFails) throw StateError('the disk is full');
  }

  @override
  Future<void> stop() async {
    if (stopFails) throw StateError('the queue would not stop');
    stopped = true;
  }

  @override
  Future<void> resume() async => stopped = false;
}

void main() {
  Widget accountScreen(TestHarness harness) =>
      harness.wrap(const AccountScreen());

  /// Registers what `app.dart` registers, in its order.
  void registerWriters(TestHarness harness) {
    harness.authService.addAccountDataWriter(_NotesWriter(harness.noteService));
    harness.authService.addAccountDataWriter(harness.syncModule);
  }

  /// The severe records logged while [body] runs.
  Future<List<LogRecord>> severeLoggedDuring(
    Future<void> Function() body,
  ) async {
    final logged = <LogRecord>[];
    final records = Logger.root.onRecord
        .where((record) => record.level == Level.SEVERE)
        .listen(logged.add);
    try {
      await body();
    } finally {
      // Not awaited: with nothing to unwind `cancel()` completes on the root
      // zone, which a widget test's clock never turns
      // (`frontend/doc/architecture/testing.md`).
      unawaited(records.cancel());
    }
    return logged;
  }

  /// A picture this device holds and has not uploaded, on a note when
  /// [named], and no edit left in the outbox: the note itself has already
  /// reached the account.
  Future<void> pendingPicture(
    TestHarness harness, {
    required bool named,
  }) async {
    final address = 'c'.padLeft(64, 'c');
    await harness.services.blobStore.storeAttached(
      ciphertextHash: address,
      bytes: const [1, 2, 3],
    );
    if (named) {
      final note = await harness.noteService.createNote();
      await harness.noteService.attach(
        note.id,
        NoteAttachment(
          ciphertextHash: address,
          mime: 'image/png',
          width: 40,
          height: 30,
        ),
      );
    }
    await harness.snapshotQueue.flushAll();
    await harness.database.delete(harness.database.recordSnapshots).go();
    await harness.syncModule.refreshStatus();
  }

  testWithHarness(
    'the account page carries the account, and nothing about sync',
    (tester, harness) async {
      await tester.pumpWidget(accountScreen(harness));
      await tester.pumpAndSettle();

      check(find.text('Server').evaluate()).isNotEmpty();
      check(find.text('Devices and keys').evaluate()).isNotEmpty();
      check(find.text('Sign out').evaluate()).isNotEmpty();
      check(find.text('Sync').evaluate()).isEmpty();
      check(find.text('Sync now').evaluate()).isEmpty();
    },
    authService: signedInAuthService,
  );

  // Every state that used to put a sentence, a count or a way in on this
  // page, all at once: sync is reported on its own screen, reached from the
  // app bar icon beside the button that opens this one
  // (`doc/adr/0032-what-the-app-says-about-sync.md` §6).
  testWithHarness('and says nothing however sync is going', (
    tester,
    harness,
  ) async {
    await harness.noteService.createNote();
    await harness.snapshotQueue.flushAll();
    await harness.quarantine.hold(
      seq: 9,
      recordId: 'record-1',
      kind: RecordKind.note,
      clientChangeId: 'change-1',
      envelope: '{}',
      errorType: malformedPayload,
      failedInAppVersion: '1.0.0',
    );
    await harness.syncModule.refreshStatus();

    await tester.pumpWidget(accountScreen(harness));
    await tester.pumpAndSettle();

    const said = [
      'Sync now',
      'What is held',
      'Never synced on this device',
      '1 change(s) waiting to be sent',
      '1 record(s) held or not applied',
      'Some records could not be read or were refused.',
    ];
    for (final sentence in said) {
      check(find.text(sentence).evaluate()).isEmpty();
    }
  });

  // What is unsynced still decides whether the user is about to lose work,
  // so the dialog reads the status even though the page never shows it.
  testWithHarness('signing out counts what has not reached the server', (
    tester,
    harness,
  ) async {
    await harness.noteService.createNote();
    await harness.snapshotQueue.flushAll();

    await tester.pumpWidget(accountScreen(harness));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();

    check(
      find
          .text(
            '1 change(s) have not reached the server yet. Signing out now '
            'loses them for good.',
          )
          .evaluate(),
    ).isNotEmpty();

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
  });

  // A delete that never went out is never sent again, and the bytes it would
  // have freed go on counting against the account, so it is work to lose
  // like an edit is.
  testWithHarness('signing out counts a queued delete, with no edit '
      'waiting', (tester, harness) async {
    await harness.services.transactor.run(
      () => harness.services.blobStore.queueDelete('a'.padLeft(64, 'a')),
    );

    await tester.pumpWidget(accountScreen(harness));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();

    check(
      find
          .text(
            '1 change(s) have not reached the server yet. Signing out now '
            'loses them for good.',
          )
          .evaluate(),
    ).isNotEmpty();

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
  });

  // A note no longer waits for its bytes, so every other device already
  // holds a note whose picture only this device has.
  testWithHarness('signing out counts a picture whose bytes have not gone up, '
      'with no edit waiting', (tester, harness) async {
    await pendingPicture(harness, named: true);

    await tester.pumpWidget(accountScreen(harness));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();

    check(
      find
          .text(
            '1 change(s) have not reached the server yet. Signing out now '
            'loses them for good.',
          )
          .evaluate(),
    ).isNotEmpty();

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
  });

  testWithHarness('and one only a version held for a note names', (
    tester,
    harness,
  ) async {
    // The held version is what the note becomes once its editor closes, and
    // the upload pass sends what it names.
    await pendingPicture(harness, named: false);
    final note = await harness.noteService.createNote();
    await HeldNoteVersionRepository(harness.database).hold(
      note.id,
      contentJson: jsonEncode({
        'attachments': [
          {
            'hash': 'c'.padLeft(64, 'c'),
            'mime': 'image/png',
            'width': 40,
            'height': 30,
          },
        ],
      }),
      supersedes: null,
    );
    await harness.snapshotQueue.flushAll();
    await harness.database.delete(harness.database.recordSnapshots).go();
    await harness.syncModule.refreshStatus();

    await tester.pumpWidget(accountScreen(harness));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();

    check(
      find
          .text(
            '1 change(s) have not reached the server yet. Signing out now '
            'loses them for good.',
          )
          .evaluate(),
    ).isNotEmpty();

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
  });

  testWithHarness('but not a picture no note names, which is never '
      'uploaded', (tester, harness) async {
    await pendingPicture(harness, named: false);

    await tester.pumpWidget(accountScreen(harness));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();

    check(find.text('Sign out?').evaluate()).isNotEmpty();
    check(
      find.textContaining('have not reached the server yet').evaluate(),
    ).isEmpty();

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
  });

  testWithHarness('and with nothing waiting at all, warns of nothing', (
    tester,
    harness,
  ) async {
    await tester.pumpWidget(accountScreen(harness));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();

    check(find.text('Sign out?').evaluate()).isNotEmpty();
    check(
      find.textContaining('have not reached the server yet').evaluate(),
    ).isEmpty();

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
  });

  group('what is still being written when signing out is asked for', () {
    testWithHarness('with nothing settling, the dialog opens as it did', (
      tester,
      harness,
    ) async {
      registerWriters(harness);
      await tester.pumpWidget(accountScreen(harness));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Sign out'));
      await tester.pumpAndSettle();

      check(find.text('Sign out?').evaluate()).isNotEmpty();
      check(
        find.textContaining('have not reached the server yet').evaluate(),
      ).isEmpty();

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
    });

    testWithHarness(
      'with every writer registered, confirming signs out',
      (tester, harness) async {
        registerWriters(harness);
        await tester.pumpWidget(accountScreen(harness));
        await tester.pumpAndSettle();

        await tester.tap(find.text('Sign out'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Sign out and delete'));
        await tester.pumpAndSettle();

        // Reaching this at all is the point: every stop completes under a
        // widget test's fake clock, where a wait on a root-zone future would
        // not (`frontend/doc/architecture/testing.md`).
        check(harness.authService.session.value).isNull();
      },
      authService: signedInAuthService,
    );

    testWithHarness('an edit still in the debounce buffer is counted', (
      tester,
      harness,
    ) async {
      registerWriters(harness);
      await harness.noteService.createNote();

      await tester.pumpWidget(accountScreen(harness));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sign out'));
      await tester.pumpAndSettle();

      check(
        find
            .text(
              '1 change(s) have not reached the server yet. Signing out now '
              'loses them for good.',
            )
            .evaluate(),
      ).isNotEmpty();

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
    });

    testWithHarness('an editor closed with an edit still settling is counted, '
        'because the dialog waits for it', (tester, harness) async {
      registerWriters(harness);
      final note = await harness.noteService.createNote();
      await harness.noteService.flushPending(note.id);
      await harness.database.delete(harness.database.recordSnapshots).go();
      final session = await EditorSession.open(
        noteId: note.id,
        noteService: harness.noteService,
        labelService: harness.labelService,
      );
      final writing = Completer<void>();
      session.settleBehind(
        writing.future.then(
          (_) =>
              harness.noteService.updateTitle(note.id, 'closed a moment ago'),
        ),
      );
      session.dispose();

      await tester.pumpWidget(accountScreen(harness));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sign out'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      check(find.text('Sign out?').evaluate()).isEmpty();

      writing.complete();
      await tester.pumpAndSettle();

      check(
        find
            .text(
              '1 change(s) have not reached the server yet. Signing out now '
              'loses them for good.',
            )
            .evaluate(),
      ).isNotEmpty();

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
    });

    testWithHarness(
      'a settle that fails still opens the dialog, says what is lost, and '
      'signing out still works',
      (tester, harness) async {
        final writer = _FailingWriter(settleFails: true);
        harness.authService.addAccountDataWriter(writer);
        await harness.noteService.createNote();
        await harness.snapshotQueue.flushAll();
        await tester.pumpWidget(accountScreen(harness));
        await tester.pumpAndSettle();

        final logged = await severeLoggedDuring(() async {
          await tester.tap(find.text('Sign out'));
          await tester.pumpAndSettle();
        });

        check(logged).length.equals(1);
        check(
          find.textContaining('1 change(s) have not reached').evaluate(),
        ).isNotEmpty();
        check(
          find
              .text('Some recent changes could not be saved and will be lost.')
              .evaluate(),
        ).isNotEmpty();

        await tester.tap(find.text('Sign out and delete'));
        await tester.pumpAndSettle();

        check(writer.stopped).isTrue();
        check(harness.authService.session.value).isNull();
      },
      authService: signedInAuthService,
    );

    testWithHarness(
      'a sign-out that fails says so, and leaves the page and the session '
      'where they were',
      (tester, harness) async {
        harness.authService.addAccountDataWriter(
          _FailingWriter(stopFails: true),
        );
        await tester.pumpWidget(accountScreen(harness));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Sign out'));
        await tester.pumpAndSettle();

        final logged = await severeLoggedDuring(() async {
          await tester.tap(find.text('Sign out and delete'));
          await tester.pumpAndSettle();
        });

        check(logged).length.equals(1);
        check(
          find
              .text(
                'Signing out did not finish, so this device is still signed '
                'in.',
              )
              .evaluate(),
        ).isNotEmpty();
        check(find.byType(AccountScreen).evaluate()).isNotEmpty();
        check(harness.authService.session.value).isNotNull();
      },
      authService: signedInAuthService,
    );
  });

  testWithHarness(
    'a signed-in device is offered a passphrase, and reaches it',
    (tester, harness) async {
      await tester.pumpWidget(accountScreen(harness));
      await tester.pumpAndSettle();
      check(find.text('Passphrase').evaluate()).isNotEmpty();

      await tester.tap(find.text('Passphrase'));
      await tester.pumpAndSettle();

      check(find.byType(PassphraseScreen).evaluate()).isNotEmpty();
    },
    authService: signedInAuthService,
  );

  testWithHarness('and a signed-out one is offered nothing to set it on', (
    tester,
    harness,
  ) async {
    await tester.pumpWidget(accountScreen(harness));
    await tester.pumpAndSettle();

    check(find.text('Passphrase').evaluate()).isEmpty();
  });

  group('putting back keys the server lost', () {
    final uploaded = <String>[];

    setUp(uploaded.clear);

    /// A server missing its `account_key_material` row, which accepts the
    /// repair unless [restoreStatus] says otherwise.
    http.Client keylessServer({int restoreStatus = 204}) => MockClient((
      request,
    ) async {
      return switch ((request.method, request.url.path)) {
        ('GET', '/account/key-material') => http.Response(
          '{"error":"no_key_material"}',
          404,
        ),
        ('POST', '/account/key-material:restore') => () {
          uploaded.add(
            (jsonDecode(request.body) as Map<String, Object?>)['material_json']!
                as String,
          );
          return http.Response(
            restoreStatus == 204 ? '{}' : '{"error":"key_material_exists"}',
            restoreStatus,
          );
        }(),
        _ => http.Response('{"error":"unexpected_call"}', 400),
      };
    });

    testWithHarness(
      'the offer names what the repair costs before it runs',
      (tester, harness) async {
        // The passphrase wrap cannot be rebuilt from the keyring, so the
        // account comes back without one -- said before it happens rather
        // than after (`doc/recovery.md`).
        await tester.pumpWidget(accountScreen(harness));
        await tester.pumpAndSettle();

        await tester.tap(find.text("Put this account's keys back"));
        await tester.pumpAndSettle();

        check(
          find
              .textContaining('The passphrase cannot be rebuilt from the keys')
              .evaluate(),
        ).isNotEmpty();

        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        check(uploaded).isEmpty();
      },
      authService: signedInAuthService,
      accountServer: keylessServer(),
    );

    testWithHarness(
      'confirming uploads this device keyring, and the offer goes',
      (tester, harness) async {
        await tester.pumpWidget(accountScreen(harness));
        await tester.pumpAndSettle();

        await tester.tap(find.text("Put this account's keys back"));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, 'Put them back'));
        await tester.pumpAndSettle();

        // The recovery wrap alone, and it opens with this device's own code.
        check(uploaded).length.equals(1);
        check(KeyMaterial.decode(uploaded.single).hasPassphrase).isFalse();
        check(harness.authModule.keysMissing.value).isFalse();
        check(find.text("Put this account's keys back").evaluate()).isEmpty();
      },
      authService: signedInAuthService,
      accountServer: keylessServer(),
    );

    testWithHarness(
      'a repair another device already made is reported as that',
      (tester, harness) async {
        await tester.pumpWidget(accountScreen(harness));
        await tester.pumpAndSettle();

        await tester.tap(find.text("Put this account's keys back"));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, 'Put them back'));
        await tester.pumpAndSettle();

        check(
          find
              .text(
                'Another device had already put the keys back, so nothing '
                'changed.',
              )
              .evaluate(),
        ).isNotEmpty();
        // Still keys back, so the offer goes either way.
        check(harness.authModule.keysMissing.value).isFalse();
      },
      authService: signedInAuthService,
      accountServer: keylessServer(restoreStatus: 409),
    );
  });
}
