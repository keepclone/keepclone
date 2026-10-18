import 'package:checks/checks.dart';
import 'package:flutter/material.dart' hide Card;
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/auth/account_screen.dart';
import 'package:keepclone/auth/connect_screen.dart';
import 'package:keepclone/auth/devices_screen.dart';
import 'package:keepclone/auth/opening_screen.dart';
import 'package:keepclone/auth/passphrase_screen.dart';
import 'package:keepclone/auth/secret_crossing.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/secure_store_adapter.dart';
import 'package:keepclone/main.dart';
import 'package:keepclone/settings/theme_choice.dart';
import 'package:keepclone/settings/theme_mode_store.dart';
import 'package:keepclone/notes/labels/labels_screen.dart';

import '../support/core_harness.dart';
import '../support/fake_core_client.dart';

/// The string that must not turn up anywhere a person can read it.
///
/// It is what the fake handle's `toString()` answers **and** what a
/// refusal carries as its message, so a surface that interpolated a
/// `Command`, a `Reply` or a `Failure` into a `Text` or a `SnackBar`
/// would show it.
///
/// What this file claims is what it walks: each of the five screens,
/// the notes list, its drawer and its label sheet, the trash and the
/// labels screen, **both** answered and refused; the recovery kit's
/// question over the open phase, and its "could not be made" after a
/// refused mint; and the `Text` and `SelectableText` widgets in the
/// tree at that moment.
/// It says nothing about a log line, about a field's own controller
/// (the platform hands typed text over as a `String`), or about a
/// surface no test below opens.
const _poison = 'correct-horse-battery-staple';

void main() {
  testWidgets('the connect screen renders nothing the core handed it', (
    tester,
  ) async {
    await CoreHarness(
      core: _core(),
    ).pump(tester, (core) => ConnectScreen(core: core, crossing: _Crossing()));
    await tester.enterText(
      find.byType(TextField).first,
      'https://notes.example.com',
    );
    await tester.tap(find.text('Test connection'));
    await tester.pumpAndSettle();
    _nothingShows(tester);

    await tester.tap(find.text('Create a new account instead'));
    await tester.pumpAndSettle();
    _nothingShows(tester);
    await tester.tap(find.text('Create account'));
    await tester.pumpAndSettle();
    _nothingShows(tester);
  });

  testWidgets('a refused connect renders nothing the core handed it', (
    tester,
  ) async {
    await CoreHarness(
      core: _core(refusing: true),
    ).pump(tester, (core) => ConnectScreen(core: core, crossing: _Crossing()));
    await tester.enterText(
      find.byType(TextField).first,
      'https://notes.example.com',
    );
    await tester.tap(find.text('Test connection'));
    await tester.pumpAndSettle();

    _nothingShows(tester);
  });

  testWidgets('the opening screen renders nothing the core handed it', (
    tester,
  ) async {
    await CoreHarness(
      core: _core(refusing: true),
    ).pump(tester, (core) => OpeningScreen(core: core, appVersion: '9.9.9'));
    _nothingShows(tester);
  });

  testWidgets('the passphrase screen renders nothing the core handed it', (
    tester,
  ) async {
    await CoreHarness(core: _core(refusing: true)).pump(
      tester,
      (core) => PassphraseScreen(core: core, crossing: _Crossing()),
    );
    _nothingShows(tester);
  });

  testWidgets('the devices screen renders nothing the core handed it', (
    tester,
  ) async {
    await CoreHarness(
      core: _core(),
    ).pump(tester, (core) => DevicesScreen(core: core, crossing: _Crossing()));
    _nothingShows(tester);

    await tester.tap(find.text('Create a key for a new device'));
    await tester.pumpAndSettle();
    expect(find.textContaining(_poison), findsOneWidget);
  });

  testWidgets('a refused devices list renders nothing the core handed it', (
    tester,
  ) async {
    await CoreHarness(
      core: _core(refusing: true),
    ).pump(tester, (core) => DevicesScreen(core: core, crossing: _Crossing()));
    _nothingShows(tester);

    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    _nothingShows(tester);
  });

  testWidgets('the account screen renders nothing the core handed it', (
    tester,
  ) async {
    await CoreHarness(
      core: _core(),
    ).pump(tester, (core) => AccountScreen(core: core, crossing: _Crossing()));
    _nothingShows(tester);

    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();
    _nothingShows(tester);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
  });

  testWidgets('a refused account screen renders nothing the core handed it', (
    tester,
  ) async {
    await CoreHarness(
      core: _core(refusing: true),
    ).pump(tester, (core) => AccountScreen(core: core, crossing: _Crossing()));
    _nothingShows(tester);

    await tester.tap(find.text('Recovery kit'));
    await tester.pumpAndSettle();
    _nothingShows(tester);
  });

  testWidgets('the list on the open phase renders nothing either', (
    tester,
  ) async {
    await CoreHarness(core: _core(open: true, kitSaved: true)).pump(
      tester,
      (core) => PhaseRoute(
        core: core,
        themeChoice: _systemTheme(),
        onAppLog: _noLog,
        onStartOver: _noStartOver,
      ),
    );
    _nothingShows(tester);

    await _walkTheBatchBar(tester);
    await _walkTheDrawer(tester);
  });

  testWidgets('and a list whose writes were refused renders nothing either', (
    tester,
  ) async {
    // The view answers, so there is a card to select; every write and
    // every read the bar and the sheets make is refused, so each
    // sentence they write from a `Failure` is on screen in turn.
    await CoreHarness(
      core: _core(open: true, kitSaved: true, refusingWrites: true),
    ).pump(
      tester,
      (core) => PhaseRoute(
        core: core,
        themeChoice: _systemTheme(),
        onAppLog: _noLog,
        onStartOver: _noStartOver,
      ),
    );

    await _walkTheBatchBar(tester);
    // The walk's last step is the sort, and its refusal is on screen:
    // the sentences the walk checked were written, not skipped.
    expect(
      find.text('The sort could not be changed. Try again.'),
      findsOneWidget,
    );
    await _toggleTheLayout(tester);
    expect(
      find.text('The layout could not be changed. Try again.'),
      findsOneWidget,
    );
    await _walkTheDrawer(tester, refused: true);
  });

  testWidgets('a labels screen whose writes were refused renders nothing', (
    tester,
  ) async {
    await CoreHarness(
      core: _core(refusingWrites: true, answeringLabels: true),
    ).pump(tester, (core) => LabelsScreen.create(core: core));

    await _walkTheLabels(tester);
    expect(
      find.text('Your labels could not be changed. Try again.'),
      findsOneWidget,
    );
  });

  testWidgets('and a list whose view was refused renders nothing either', (
    tester,
  ) async {
    // The settings answer here, which is what gets the screen past its
    // own start: the sentence on screen is then the one written from the
    // core's `Failure`, and that is the only place the list holds one.
    await CoreHarness(
      core: _core(open: true, kitSaved: true, refusingViews: true),
    ).pump(
      tester,
      (core) => PhaseRoute(
        core: core,
        themeChoice: _systemTheme(),
        onAppLog: _noLog,
        onStartOver: _noStartOver,
      ),
    );

    _nothingShows(tester);
    expect(
      find.text('Your notes could not be read. Try again.'),
      findsOneWidget,
    );

    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    _nothingShows(tester);
  });

  testWidgets('and a refused list renders nothing either', (tester) async {
    await CoreHarness(core: _core(refusing: true, open: true)).pump(
      tester,
      (core) => PhaseRoute(
        core: core,
        themeChoice: _systemTheme(),
        onAppLog: _noLog,
        onStartOver: _noStartOver,
      ),
    );
    _nothingShows(tester);

    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    _nothingShows(tester);

    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();
    _nothingShows(tester);

    await _walkTheDrawer(tester);
  });

  testWidgets('the kit offer renders nothing, asked and then refused', (
    tester,
  ) async {
    // The settings answer with the kit unsaved, so the open phase asks;
    // the mint alone is refused, so the refusal reaches the sentence
    // that says the kit could not be made.
    await CoreHarness(core: _core(open: true, refusingTheKit: true)).pump(
      tester,
      (core) => PhaseRoute(
        core: core,
        themeChoice: _systemTheme(),
        onAppLog: _noLog,
        onStartOver: _noStartOver,
      ),
    );
    expect(find.text('Save your recovery kit?'), findsOneWidget);
    _nothingShows(tester);

    await tester.tap(find.text('Show the kit'));
    await tester.pumpAndSettle();
    expect(find.textContaining('could not be made'), findsOneWidget);
    _nothingShows(tester);

    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(find.text('Shopping'), findsOneWidget);
    _nothingShows(tester);
  });

  testWidgets('the kit dialog is the one place a secret is on screen', (
    tester,
  ) async {
    await CoreHarness(
      core: _core(),
    ).pump(tester, (core) => AccountScreen(core: core, crossing: _Crossing()));

    await tester.tap(find.text('Recovery kit'));
    await tester.pumpAndSettle();

    // The exception, and the reason the walk above can be trusted: the
    // same assertion run here finds it.
    expect(find.textContaining(_poison), findsOneWidget);

    await tester.tap(find.text('I have saved this'));
    await tester.pumpAndSettle();
    _nothingShows(tester);
  });
}

/// Selects the card and walks everything that acts on a selection — the
/// bar, the colour sheet, the overflow and the trash question — then
/// the sort sheet and a sort chosen, which is every place the list
/// writes a sentence about a batch or a sort.
Future<void> _walkTheBatchBar(WidgetTester tester) async {
  await tester.longPress(find.text('Shopping'));
  await tester.pumpAndSettle();
  _nothingShows(tester);

  await tester.tap(find.byTooltip('Unpin'));
  await tester.pumpAndSettle();
  _nothingShows(tester);

  await tester.tap(find.byTooltip('Colour'));
  await tester.pumpAndSettle();
  await tester.tap(find.byTooltip('Coral'));
  await tester.pumpAndSettle();
  _nothingShows(tester);
  // A refused colour closes the sheet by itself.
  if (find.byTooltip('Coral').evaluate().isNotEmpty) {
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
  }

  await _walkTheLabelSheet(tester);

  await tester.tap(find.byTooltip('More options'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Delete'));
  await tester.pumpAndSettle();
  _nothingShows(tester);
  if (find.text('Cancel').evaluate().isNotEmpty) {
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
  }

  await tester.tap(find.byTooltip('More options'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Archive'));
  await tester.pumpAndSettle();
  _nothingShows(tester);

  if (find.byTooltip('Cancel selection').evaluate().isNotEmpty) {
    await tester.tap(find.byTooltip('Cancel selection'));
    await tester.pumpAndSettle();
  }
  await tester.tap(find.byTooltip('Sort order'));
  await tester.pumpAndSettle();
  _nothingShows(tester);
  await tester.tap(find.text('Title'));
  await tester.pumpAndSettle();
  _nothingShows(tester);
}

/// Taps the list's column toggle: a write the core may refuse.
Future<void> _toggleTheLayout(WidgetTester tester) async {
  await tester.tap(find.byTooltip('List view'));
  await tester.pumpAndSettle();
  _nothingShows(tester);
}

/// Opens the label sheet over the selection, ticks a label and creates
/// one: every sentence the sheet writes, inside it, and closes it.
Future<void> _walkTheLabelSheet(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Label'));
  await tester.pumpAndSettle();
  _nothingShows(tester);

  await tester.tap(find.text('Groceries'));
  await tester.pumpAndSettle();
  _nothingShows(tester);

  await tester.enterText(
    find.byKey(const ValueKey('label-sheet-field')),
    'Errands',
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('Create "Errands"'));
  await tester.pumpAndSettle();
  _nothingShows(tester);

  await tester.tapAt(const Offset(10, 10));
  await tester.pumpAndSettle();
}

/// Opens the drawer, walks the trash and the labels screen, answers a
/// destination a later unit owns, and goes on to the account — which is
/// every place the list can put words on screen without the editor.
///
/// [refused] says the writes were refused, so the trash's refusal is on
/// screen when it is checked: the sentence was written, not skipped.
Future<void> _walkTheDrawer(WidgetTester tester, {bool refused = false}) async {
  await _openTheDrawer(tester);
  _nothingShows(tester);

  await tester.tap(find.text('Trash'));
  await tester.pumpAndSettle();
  _nothingShows(tester);
  await _walkTheTrash(tester, refused: refused);
  await _openTheDrawer(tester);
  await tester.tap(
    find.descendant(of: find.byType(Drawer), matching: find.text('Notes')),
  );
  await tester.pumpAndSettle();

  for (final entry in ['Edit', 'Create new label']) {
    await _openTheDrawer(tester);
    await tester.tap(find.text(entry));
    await tester.pumpAndSettle();
    _nothingShows(tester);
    await _walkTheLabels(tester);
    await tester.pageBack();
    await tester.pumpAndSettle();
  }

  await _openTheDrawer(tester);
  await _scrollTheDrawerTo(tester, 'Settings');
  await tester.tap(find.text('Settings'));
  await tester.pumpAndSettle();
  _nothingShows(tester);
  await tester.pageBack();
  await tester.pumpAndSettle();

  await _openTheDrawer(tester);
  await _scrollTheDrawerTo(tester, 'Account');
  _nothingShows(tester);
  await tester.tap(find.text('Account'));
  await tester.pumpAndSettle();
  expect(find.byType(AccountScreen), findsOneWidget);
  _nothingShows(tester);
}

Future<void> _openTheDrawer(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Open navigation menu'));
  await tester.pumpAndSettle();
}

Future<void> _scrollTheDrawerTo(WidgetTester tester, String entry) =>
    tester.scrollUntilVisible(
      find.text(entry).hitTestable(),
      100,
      scrollable: find.descendant(
        of: find.byType(Drawer),
        matching: find.byType(Scrollable),
      ),
    );

/// Restores the card, deletes it forever and empties the trash, each
/// question confirmed: every sentence and question the trash writes.
Future<void> _walkTheTrash(WidgetTester tester, {required bool refused}) async {
  if (find.byTooltip('Restore').evaluate().isEmpty) return;
  await tester.tap(find.byTooltip('Restore'));
  await tester.pumpAndSettle();
  _nothingShows(tester);
  if (refused) {
    expect(
      find.text('That note could not be restored. Try again.'),
      findsOneWidget,
    );
  }

  await tester.tap(find.byTooltip('Delete forever'));
  await tester.pumpAndSettle();
  _nothingShows(tester);
  await tester.tap(find.widgetWithText(TextButton, 'Delete forever'));
  await tester.pumpAndSettle();
  _nothingShows(tester);

  await tester.tap(find.byTooltip('More options'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Empty trash'));
  await tester.pumpAndSettle();
  _nothingShows(tester);
  await tester.tap(find.widgetWithText(TextButton, 'Empty trash'));
  await tester.pumpAndSettle();
  _nothingShows(tester);
}

/// Creates a label, renames one, and restores and purges a trashed one:
/// every sentence and question the labels screen writes. On a screen
/// whose `Labels` was refused, only the trouble is there to check.
Future<void> _walkTheLabels(WidgetTester tester) async {
  final create = find.byKey(const ValueKey('create-label-field'));
  if (create.evaluate().isEmpty) return;
  await tester.enterText(create, 'Errands');
  await tester.pumpAndSettle();
  await tester.tap(find.byTooltip('Create'));
  await tester.pumpAndSettle();
  _nothingShows(tester);

  await tester.tap(find.bySemanticsLabel('Rename Groceries'));
  await tester.pumpAndSettle();
  await tester.enterText(
    find.byKey(const ValueKey('rename-label-field')),
    'Food',
  );
  await tester.tap(find.byTooltip('Done'));
  await tester.pumpAndSettle();
  _nothingShows(tester);

  await tester.tap(find.bySemanticsLabel('Restore Old'));
  await tester.pumpAndSettle();
  _nothingShows(tester);

  await tester.tap(find.bySemanticsLabel('Delete Old forever'));
  await tester.pumpAndSettle();
  _nothingShows(tester);
  await tester.tap(find.widgetWithText(TextButton, 'Delete forever'));
  await tester.pumpAndSettle();
  _nothingShows(tester);
}

/// Every `Text` and `SelectableText` in the tree, checked for the
/// plaintext.
///
/// Fields are deliberately not walked: what a person typed is in the
/// controller by construction, because the platform hands text over as
/// a `String`. The claim is about what a screen renders **of what the
/// core answered**.
void _nothingShows(WidgetTester tester) {
  for (final text in tester.widgetList<Text>(find.byType(Text))) {
    check(
      because: 'a Text renders it',
      text.data ?? '',
    ).not((it) => it.contains(_poison));
  }
  for (final text in tester.widgetList<SelectableText>(
    find.byType(SelectableText),
  )) {
    check(
      because: 'a SelectableText renders it',
      text.data ?? '',
    ).not((it) => it.contains(_poison));
  }
}

/// A handle whose `toString()` **is** the plaintext, so a rendering
/// that reached it shows it rather than hiding behind a generated
/// value with nothing to print.
final class _Handle implements SecretString {
  _Handle(this.plaintext);

  final String plaintext;

  @override
  void dispose() {}

  @override
  bool get isDisposed => false;

  @override
  String toString() => plaintext;
}

final class _Crossing implements SecretCrossing {
  @override
  Future<SecretString> of(String text) async => _Handle(text);

  @override
  Future<String> revealed(SecretString secret) async =>
      (secret as _Handle).plaintext;
}

/// A core that answers every command this slice sends with a value
/// carrying the plaintext, or refuses with one.
FakeCoreClient _core({
  bool refusing = false,
  bool open = false,
  bool kitSaved = false,
  bool refusingViews = false,
  bool refusingWrites = false,
  bool refusingTheKit = false,
  bool answeringLabels = false,
}) => FakeCoreClient(
  answering: (command) {
    if (open && command is Command_Start) {
      return const Reply.started();
    }
    if (open && command is Command_Phase) {
      return const Reply.phase(phase: Phase.open());
    }
    if (answeringLabels && command is Command_Labels) {
      return const Reply.labels(labels: _labels);
    }
    if (refusingWrites &&
        (command is Command_Restore ||
            command is Command_DeleteForever ||
            command is Command_CreateLabel ||
            command is Command_AddLabel ||
            command is Command_RenameLabel ||
            command is Command_RestoreLabel ||
            command is Command_PurgeLabel ||
            command is Command_SetPinned ||
            command is Command_SetColour ||
            command is Command_SetArchived ||
            command is Command_TrashWindow ||
            command is Command_SetNoteSort ||
            command is Command_SetNoteLayout ||
            command is Command_Labels ||
            command is Command_LabelsMatching)) {
      return const Reply.refused(failure: Failure.internal(message: _poison));
    }
    if (refusingViews &&
        (command is Command_ViewCount || command is Command_ViewWindow)) {
      return const Reply.refused(failure: Failure.internal(message: _poison));
    }
    if (refusingTheKit && command is Command_RecoveryKit) {
      return const Reply.refused(failure: Failure.internal(message: _poison));
    }
    if (refusing) {
      return const Reply.refused(failure: Failure.internal(message: _poison));
    }
    return switch (command) {
      Command_ServerInfo() => const Reply.serverDescribed(
        server: ServerDescription(
          registrationOpen: true,
          apiVersion: 7,
          minApiVersion: 1,
          thisAppApiVersion: 7,
          tooOld: false,
        ),
      ),
      Command_CreateAccount() => Reply.accountCreated(
        accountId: 'account-1',
        apiKey: _Handle(_poison),
      ),
      Command_RecoveryKit() => Reply.recoveryKit(
        serverUrl: 'https://notes.example.com',
        apiKey: _Handle(_poison),
        recoveryCode: _Handle(_poison),
      ),
      Command_Enrol() => const Reply.enrolled(
        accountId: 'account-1',
        deviceId: 'device-1',
      ),
      Command_MintApiKey() => Reply.apiKeyMinted(
        keyId: 'key-2',
        apiKey: _Handle(_poison),
      ),
      Command_Devices() => const Reply.devices(
        devices: [
          Device(
            id: 'row-1',
            deviceId: 'device-1',
            createdAt: '2026-09-01',
            lastSeenAt: '2026-09-21',
            current: true,
          ),
        ],
      ),
      Command_ApiKeys() => const Reply.apiKeys(
        keys: [ApiKey(id: 'key-1', createdAt: '2026-09-02')],
      ),
      Command_Settings() => Reply.settings(
        settings: Settings(
          account: AccountSettings(
            snapshotCadenceSeconds: 60,
            recoveryKitSaved: kitSaved,
          ),
          device: const DeviceSettings(
            noteSort: ViewSort.manual(),
            noteLayout: NoteLayout.grid,
          ),
        ),
      ),
      Command_OpenView() => const Reply.viewOpened(viewId: 'view-1'),
      Command_ViewCount() => const Reply.counted(
        count: 1,
        pinnedCount: 1,
        archivedCount: 0,
      ),
      // A card carries the note's own words, which is what a list is
      // for. Nothing on it came from a `Failure` or a secret.
      Command_ViewWindow() => const Reply.window(
        cards: [
          Card(
            id: 'note-1',
            title: 'Shopping',
            preview: CardPreview(lines: [], tickedCount: 0, truncated: false),
            pinned: true,
            archived: false,
            labels: [],
            showsCheckboxes: false,
            attachments: [],
          ),
        ],
      ),
      Command_Passphrase() => const Reply.passphrase(set_: false),
      Command_TrashWindow() => const Reply.trashWindow(days: 7),
      Command_Labels() => const Reply.labels(labels: _labels),
      // The sheet's walk types a name no label on file contains.
      Command_LabelsMatching() => const Reply.labels(labels: []),
      Command_CreateLabel() => const Reply.labelCreated(labelId: 'l-made'),
      // A label's name is the person's own words, as a card's are.
      Command_LabelsCarried() => const Reply.labelsCarried(
        labels: [
          CarriedLabel(
            id: 'l-1',
            name: 'Groceries',
            coverage: LabelCoverage.none,
          ),
        ],
      ),
      _ => FakeCoreClient.plainly(command),
    };
  },
);

/// A label in use and one in the label trash, so the walk reaches every
/// row the labels screen draws.
const _labels = [
  Label(id: 'l-1', name: 'Groceries', trashed: false, aliases: []),
  Label(id: 'l-2', name: 'Old', trashed: true, aliases: []),
];

/// A theme choice over a keystore that holds nothing and keeps nothing:
/// what the route is handed where the theme is not what is tested.
ThemeChoice _systemTheme() =>
    ThemeChoice(ThemeMode.system, const ThemeModeStore(_NoKeystore()));

/// The log's screen, where the log is not what is tested.
Future<void> _noLog(BuildContext context) async {}

/// Start over, which no test here reaches.
Future<Never> _noStartOver() async =>
    throw StateError('this test does not start over');

final class _NoKeystore implements ShellSecureStore {
  const _NoKeystore();

  @override
  Future<StoreEntry> read(String name) async => const StoreEntry.value();

  @override
  Future<StoreWrite> write(String name, String value) async =>
      const StoreWrite.done();

  @override
  Future<StoreWrite> remove(String name) async => const StoreWrite.done();
}
