import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/storage_unavailable.dart';

/// Every storage drift can settle on, by the name it reports.
///
/// Written out rather than taken from `WasmStorageImplementation`, which a
/// test on a machine cannot import: the enum comes through
/// `dart:js_interop`, which only a browser build has. So this list is also
/// the vocabulary — a drift release that adds a sixth has to add it here,
/// and the version bump that brings it is what `web_artefacts_test.dart`
/// refuses to pass over.
const _opfsShared = 'opfsShared';
const _opfsLocks = 'opfsLocks';
const _sharedIndexedDb = 'sharedIndexedDb';
const _unsafeIndexedDb = 'unsafeIndexedDb';
const _inMemory = 'inMemory';

void main() {
  group('whether a browser storage keeps notes', () {
    test('the origin private file system does, either way it is reached', () {
      check(browserStorageKeepsNotes(_opfsShared)).isTrue();
      check(browserStorageKeepsNotes(_opfsLocks)).isTrue();
    });

    test('IndexedDB does, even the one drift calls unsafe', () {
      // Unsafe is about two tabs racing, not about losing the account: the
      // rows are still there on the next launch.
      check(browserStorageKeepsNotes(_sharedIndexedDb)).isTrue();
      check(browserStorageKeepsNotes(_unsafeIndexedDb)).isTrue();
    });

    test('memory does not, which is the whole of the rule', () {
      check(browserStorageKeepsNotes(_inMemory)).isFalse();
    });
  });

  group('the page that runs instead of the app', () {
    testWidgets('says so, and says why when there is a why', (tester) async {
      await tester.pumpWidget(
        const StorageUnavailableApp(reason: 'Site data is switched off.'),
      );

      expect(find.text('This browser cannot keep your notes'), findsOneWidget);
      expect(find.text('Site data is switched off.'), findsOneWidget);
    });

    testWidgets('says only the headline when nothing else is known', (
      tester,
    ) async {
      await tester.pumpWidget(const StorageUnavailableApp());

      expect(find.text('This browser cannot keep your notes'), findsOneWidget);
      expect(find.textContaining('has not started'), findsOneWidget);
    });
  });

  test('the failure keeps its reason where a log can read it', () {
    check(
      const StorageUnavailable('Site data is switched off.').toString(),
    ).contains('Site data is switched off.');
    check(const StorageUnavailable().reason).isNull();
  });
}
