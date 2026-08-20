import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:keepclone/auth/presentation/account_screen.dart';
import 'package:keepclone/auth/presentation/keys_missing_banner.dart';
import 'package:keepclone/notes/presentation/notes_list/notes_list_screen.dart';

import '../support/test_auth.dart';
import '../support/test_harness.dart';

/// What the app says when a server has lost an account's keys, and what it
/// offers to do about it.
///
/// The state is not hypothetical: an operator restores a backup that did not
/// carry `account_key_material`, the records stay sealed, and the one device
/// that can put the keyring back is the one already signed in
/// (`doc/recovery.md`).
void main() {
  /// A server whose `account_key_material` row is gone, and which accepts the
  /// repair on the route that says it is one.
  http.Client keylessServer({
    String? stored,
    List<String>? restoredWith,
    int restoreStatus = 204,
  }) => MockClient((request) async {
    final material = stored;
    return switch ((request.method, request.url.path)) {
      ('GET', '/account/key-material') when material == null => http.Response(
        '{"error":"no_key_material"}',
        404,
      ),
      ('GET', '/account/key-material') => http.Response(
        jsonEncode({'material_json': material}),
        200,
      ),
      ('POST', '/account/key-material:restore') => () {
        restoredWith?.add(request.body);
        return http.Response(
          restoreStatus == 204 ? '{}' : '{"error":"key_material_exists"}',
          restoreStatus,
        );
      }(),
      _ => http.Response('{"error":"unexpected_call"}', 400),
    };
  });

  testWithHarness(
    'a device whose server lost the account keys is told, on the list',
    (tester, harness) async {
      await tester.pumpWidget(harness.wrap(const NotesListScreen()));
      await tester.pumpAndSettle();

      check(find.byType(KeysMissingBanner).evaluate()).isNotEmpty();
      check(find.text('Put them back').evaluate()).isNotEmpty();
    },
    authService: signedInAuthService,
    accountServer: keylessServer(),
  );

  testWithHarness(
    'and an account whose keys are where they should be says nothing',
    (tester, harness) async {
      await tester.pumpWidget(harness.wrap(const NotesListScreen()));
      await tester.pumpAndSettle();

      check(find.text('Put them back').evaluate()).isEmpty();
    },
    authService: signedInAuthService,
    accountServer: keylessServer(stored: '{"v":1,"wraps":[]}'),
  );

  testWithHarness(
    'the banner is not a gate: the notes are still there',
    (tester, harness) async {
      // The device holds the keyring, reads every note and goes on syncing.
      // Blocking the list would take away the half that works.
      await harness.noteService.createNote();

      await tester.pumpWidget(harness.wrap(const NotesListScreen()));
      await tester.pumpAndSettle();

      check(find.text('Put them back').evaluate()).isNotEmpty();
      check(find.text('Untitled note').evaluate()).isNotEmpty();
    },
    authService: signedInAuthService,
    accountServer: keylessServer(),
  );

  testWithHarness(
    'and it reaches the account screen, where the offer is',
    (tester, harness) async {
      await tester.pumpWidget(harness.wrap(const NotesListScreen()));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Put them back'));
      await tester.pumpAndSettle();

      check(find.byType(AccountScreen).evaluate()).isNotEmpty();
      check(find.text("Put this account's keys back").evaluate()).isNotEmpty();
    },
    authService: signedInAuthService,
    accountServer: keylessServer(),
  );

  testWithHarness(
    'an account that is fine is offered no repair',
    (tester, harness) async {
      await tester.pumpWidget(harness.wrap(const AccountScreen()));
      await tester.pumpAndSettle();

      check(find.text("Put this account's keys back").evaluate()).isEmpty();
    },
    authService: signedInAuthService,
    accountServer: keylessServer(stored: '{"v":1,"wraps":[]}'),
  );
}
