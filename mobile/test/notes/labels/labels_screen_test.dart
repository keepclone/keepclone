import 'dart:async';

import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/notes/labels/labels_screen.dart';

import '../../support/fake_core_client.dart';

/// The account's labels as this test's core keeps them, in the order
/// `Labels` answers them.
///
/// The collision rules below are this fake's, standing in for the
/// core's so a test can see the screen send and draw; the screen under
/// test decides none of them.
final class _Labels {
  _Labels(this.labels);

  List<Label> labels;

  /// What the next write is refused with, once.
  Failure? refuseNext;

  /// Every write throws, as a core that is gone does.
  var gone = false;

  /// Answers `LabelCreated` and records nothing, so a row that appears
  /// can only have been drawn from a later `Labels` read.
  var createsNothing = false;

  var _minted = 0;

  late final core = FakeCoreClient(answering: _answer);

  Reply _answer(Command command) {
    if (command is Command_Labels) return Reply.labels(labels: labels);
    if (gone) throw StateError('the core is gone');
    final refusal = refuseNext;
    if (refusal != null) {
      refuseNext = null;
      return Reply.refused(failure: refusal);
    }
    return switch (command) {
      Command_CreateLabel(:final name) => _create(name),
      Command_RenameLabel(:final labelId, :final name) => _replace(
        labelId,
        (label) => Label(
          id: label.id,
          name: name,
          trashed: label.trashed,
          aliases: label.aliases,
        ),
      ),
      Command_TrashLabel(:final labelId) => _replace(
        labelId,
        (label) => Label(
          id: label.id,
          name: label.name,
          trashed: true,
          aliases: label.aliases,
        ),
      ),
      Command_RestoreLabel(:final labelId) => _replace(
        labelId,
        (label) => Label(
          id: label.id,
          name: label.name,
          trashed: false,
          aliases: label.aliases,
        ),
      ),
      Command_PurgeLabel(:final labelId) => _purge(labelId),
      _ => const Reply.done(),
    };
  }

  Reply _create(String name) {
    if (createsNothing) return const Reply.labelCreated(labelId: 'ghost');
    for (final label in labels) {
      if (label.name == name && label.trashed) {
        _replace(
          label.id,
          (label) => Label(
            id: label.id,
            name: label.name,
            trashed: false,
            aliases: label.aliases,
          ),
        );
        return Reply.labelCreated(labelId: label.id);
      }
    }
    final id = 'made-${++_minted}';
    labels = [
      ...labels,
      Label(id: id, name: name, trashed: false, aliases: []),
    ];
    return Reply.labelCreated(labelId: id);
  }

  Reply _replace(String labelId, Label Function(Label label) change) {
    labels = [
      for (final label in labels)
        if (label.id == labelId) change(label) else label,
    ];
    return const Reply.done();
  }

  /// Refuses a label outside the label trash, as the core does.
  Reply _purge(String labelId) {
    final active = labels.any((label) => label.id == labelId && !label.trashed);
    if (active) {
      return Reply.refused(failure: Failure.labelNotInTrash(labelId: labelId));
    }
    labels = [
      for (final label in labels)
        if (label.id != labelId) label,
    ];
    return const Reply.done();
  }

  /// The commands sent since [from], leaving out the reads.
  List<Command> writesSince(int from) => core.commands
      .skip(from)
      .where((command) => command is! Command_Labels)
      .toList();
}

const _work = Label(id: 'l-work', name: 'Work', trashed: false, aliases: []);
const _home = Label(id: 'l-home', name: 'Home', trashed: false, aliases: []);
const _old = Label(id: 'l-old', name: 'Old', trashed: true, aliases: []);

Future<void> _pump(
  WidgetTester tester,
  CoreClient core, {
  bool creating = false,
}) async {
  tester.view.physicalSize = const Size(400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: creating
          ? LabelsScreen.create(core: core)
          : LabelsScreen.edit(core: core),
    ),
  );
  await tester.pumpAndSettle();
}

/// A core whose replies to the commands [withholds] picks are held until
/// [release]: what a reply that lands after the screen went looks like.
final class _Withholding implements CoreClient {
  _Withholding(this._core, this.withholds);

  final FakeCoreClient _core;
  final bool Function(Command command) withholds;
  final _gate = Completer<void>();

  @override
  Stream<CoreEvent> get events => _core.events;

  @override
  Sent send(Command command) {
    final sent = _core.send(command);
    if (!withholds(command)) return sent;
    return Sent(sent.commandId, _gate.future.then((_) => sent.reply));
  }

  void release() => _gate.complete();
}

/// The route the labels screen was pushed on by [_pumpPushed].
Route<void>? _labelsRoute;

/// The labels screen pushed over a host, so it can be taken off the
/// navigator from under a question it asked.
Future<void> _pumpPushed(WidgetTester tester, CoreClient core) async {
  tester.view.physicalSize = const Size(400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => FilledButton(
          onPressed: () => Navigator.of(context).push(
            _labelsRoute = MaterialPageRoute<void>(
              builder: (_) => LabelsScreen.edit(core: core),
            ),
          ),
          child: const Text('open the labels'),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open the labels'));
  await tester.pumpAndSettle();
}

Future<void> _removeTheScreen(WidgetTester tester) async {
  tester
      .state<NavigatorState>(find.byType(Navigator).first)
      .removeRoute(_labelsRoute!);
  await tester.pump();
}

/// Sends nothing more and throws nothing once released.
Future<void> _goAndRelease(WidgetTester tester, _Withholding withheld) async {
  await tester.pump();
  await tester.pumpWidget(const SizedBox.shrink());
  withheld.release();
  await tester.pumpAndSettle();
  check(tester.takeException()).isNull();
}

final _createField = find.byKey(const ValueKey('create-label-field'));
final _renameField = find.byKey(const ValueKey('rename-label-field'));

Future<void> _type(WidgetTester tester, Finder field, String text) async {
  await tester.tap(field);
  await tester.pumpAndSettle();
  await tester.enterText(field, text);
  await tester.pumpAndSettle();
}

Future<void> _create(WidgetTester tester, String name) async {
  await _type(tester, _createField, name);
  await tester.tap(find.byTooltip('Create'));
  await tester.pumpAndSettle();
}

Future<void> _openRename(WidgetTester tester, String name) async {
  await tester.tap(find.bySemanticsLabel('Rename $name'));
  await tester.pumpAndSettle();
}

Future<void> _rename(WidgetTester tester, String from, String to) async {
  await _openRename(tester, from);
  await tester.enterText(_renameField, to);
  await tester.tap(find.byTooltip('Done'));
  await tester.pumpAndSettle();
}

bool _focused(WidgetTester tester) =>
    tester.widget<TextField>(_createField).focusNode!.hasFocus;

void main() {
  group('the list', () {
    testWidgets('draws the labels in use in the order Labels answered', (
      tester,
    ) async {
      final labels = _Labels([_work, _old, _home]);
      await _pump(tester, labels.core);

      final work = tester.getTopLeft(find.text('Work')).dy;
      final home = tester.getTopLeft(find.text('Home')).dy;
      check(work).isLessThan(home);
      check(home).isLessThan(tester.getTopLeft(find.text('Deleted labels')).dy);
    });

    testWidgets('draws the trashed ones under their own heading, with '
        'restore and delete forever', (tester) async {
      final labels = _Labels([_work, _old]);
      await _pump(tester, labels.core);

      check(
        tester.getTopLeft(find.text('Old')).dy,
      ).isGreaterThan(tester.getTopLeft(find.text('Deleted labels')).dy);
      expect(find.bySemanticsLabel('Restore Old'), findsOneWidget);
      expect(find.bySemanticsLabel('Delete Old forever'), findsOneWidget);
      expect(find.bySemanticsLabel('Rename Old'), findsNothing);
    });

    testWidgets('no heading when nothing is in the label trash', (
      tester,
    ) async {
      await _pump(tester, _Labels([_work]).core);

      expect(find.text('Deleted labels'), findsNothing);
    });

    testWidgets('labels that will not read are said, and retried', (
      tester,
    ) async {
      var refusing = true;
      final core = FakeCoreClient(
        answering: (command) => refusing
            ? const Reply.refused(failure: Failure.internal(message: 'x'))
            : const Reply.labels(labels: [_work]),
      );
      await _pump(tester, core);
      expect(
        find.text('Your labels could not be read. Try again.'),
        findsOneWidget,
      );

      refusing = false;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();

      expect(find.text('Work'), findsOneWidget);
    });
  });

  group('the entry points', () {
    testWidgets('Labels lands on an idle screen', (tester) async {
      await _pump(tester, _Labels([_work]).core);

      check(_focused(tester)).isFalse();
      expect(find.byTooltip('Create'), findsNothing);
    });

    testWidgets('Create new label lands on a focused create row', (
      tester,
    ) async {
      await _pump(tester, _Labels([_work]).core, creating: true);

      check(_focused(tester)).isTrue();
      expect(find.byTooltip('Create'), findsOneWidget);
    });
  });

  group('writing', () {
    testWidgets('creating sends what was typed, then re-reads Labels', (
      tester,
    ) async {
      final labels = _Labels([_work]);
      await _pump(tester, labels.core);
      final from = labels.core.commands.length;

      await _create(tester, ' Errands ');

      check(
        labels.writesSince(from),
      ).deepEquals([const Command.createLabel(name: ' Errands ')]);
      check(labels.core.commands.last).isA<Command_Labels>();
      expect(find.text(' Errands '), findsOneWidget);
      check(_focused(tester)).isFalse();
    });

    testWidgets('a created label is drawn only from what Labels answers', (
      tester,
    ) async {
      final labels = _Labels([_work])..createsNothing = true;
      await _pump(tester, labels.core);

      await _create(tester, 'Errands');

      expect(find.text('Errands'), findsNothing);
      expect(find.byType(ListTile), findsNWidgets(2));
    });

    testWidgets('a create the core answers with a trashed label is drawn '
        'as it came', (tester) async {
      final labels = _Labels([_work, _old]);
      await _pump(tester, labels.core);

      await _create(tester, 'Old');

      expect(find.bySemanticsLabel('Rename Old'), findsOneWidget);
      expect(find.text('Deleted labels'), findsNothing);
      expect(find.text('Old'), findsOneWidget);
    });

    testWidgets('renaming sends the id and the new name, then re-reads', (
      tester,
    ) async {
      final labels = _Labels([_work, _home]);
      await _pump(tester, labels.core);
      final from = labels.core.commands.length;

      await _rename(tester, 'Home', 'House');

      check(labels.writesSince(from)).deepEquals([
        const Command.renameLabel(labelId: 'l-home', name: 'House'),
      ]);
      check(labels.core.commands.last).isA<Command_Labels>();
      expect(find.text('House'), findsOneWidget);
      expect(_renameField, findsNothing);
    });

    testWidgets('a rename that changes nothing sends nothing', (tester) async {
      final labels = _Labels([_work]);
      await _pump(tester, labels.core);
      final from = labels.core.commands.length;

      await _rename(tester, 'Work', 'Work');

      check(labels.core.commands.skip(from)).isEmpty();
      expect(_renameField, findsNothing);
    });

    testWidgets('a rename with only a space added is sent, untrimmed', (
      tester,
    ) async {
      final labels = _Labels([_work]);
      await _pump(tester, labels.core);
      final from = labels.core.commands.length;

      await _rename(tester, 'Work', 'Work ');

      check(labels.writesSince(from)).deepEquals([
        const Command.renameLabel(labelId: 'l-work', name: 'Work '),
      ]);
    });

    testWidgets('trashing asks first, saying the notes keep it', (
      tester,
    ) async {
      final labels = _Labels([_work]);
      await _pump(tester, labels.core);
      final from = labels.core.commands.length;
      await _openRename(tester, 'Work');

      await tester.tap(find.byTooltip('Delete'));
      await tester.pumpAndSettle();

      expect(find.text('Delete "Work"?'), findsOneWidget);
      expect(find.textContaining('They keep it'), findsOneWidget);
      check(labels.core.commands.skip(from)).isEmpty();

      await tester.tap(find.widgetWithText(TextButton, 'Delete'));
      await tester.pumpAndSettle();

      check(
        labels.writesSince(from),
      ).deepEquals([const Command.trashLabel(labelId: 'l-work')]);
      check(labels.core.commands.last).isA<Command_Labels>();
      expect(find.text('Deleted labels'), findsOneWidget);
    });

    testWidgets('cancelling the trash question sends nothing', (tester) async {
      final labels = _Labels([_work]);
      await _pump(tester, labels.core);
      final from = labels.core.commands.length;
      await _openRename(tester, 'Work');

      await tester.tap(find.byTooltip('Delete'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      check(labels.core.commands.skip(from)).isEmpty();
    });

    testWidgets('restoring sends RestoreLabel, then re-reads', (tester) async {
      final labels = _Labels([_work, _old]);
      await _pump(tester, labels.core);
      final from = labels.core.commands.length;

      await tester.tap(find.bySemanticsLabel('Restore Old'));
      await tester.pumpAndSettle();

      check(
        labels.writesSince(from),
      ).deepEquals([const Command.restoreLabel(labelId: 'l-old')]);
      check(labels.core.commands.last).isA<Command_Labels>();
      expect(find.bySemanticsLabel('Rename Old'), findsOneWidget);
    });

    testWidgets('purging asks first, saying the name goes from every note '
        'and its history', (tester) async {
      final labels = _Labels([_work, _old]);
      await _pump(tester, labels.core);
      final from = labels.core.commands.length;

      await tester.tap(find.bySemanticsLabel('Delete Old forever'));
      await tester.pumpAndSettle();

      expect(find.text('Delete "Old" forever?'), findsOneWidget);
      expect(
        find.textContaining(
          'removed from every note, on every device, and '
          'from their history',
        ),
        findsOneWidget,
      );
      check(labels.core.commands.skip(from)).isEmpty();

      await tester.tap(find.widgetWithText(TextButton, 'Delete forever'));
      await tester.pumpAndSettle();

      check(
        labels.writesSince(from),
      ).deepEquals([const Command.purgeLabel(labelId: 'l-old')]);
      check(labels.core.commands.last).isA<Command_Labels>();
      expect(find.text('Old'), findsNothing);
    });

    testWidgets('cancelling the purge question sends nothing', (tester) async {
      final labels = _Labels([_old]);
      await _pump(tester, labels.core);
      final from = labels.core.commands.length;

      await tester.tap(find.bySemanticsLabel('Delete Old forever'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      check(labels.core.commands.skip(from)).isEmpty();
    });
  });

  group('a refusal', () {
    testWidgets('a name in use leaves the row open with one sentence and '
        'writes nothing', (tester) async {
      final labels = _Labels([_work, _home])
        ..refuseNext = const Failure.labelNameInUse(
          name: 'core-words',
          labelId: 'label-core',
        );
      await _pump(tester, labels.core);
      final from = labels.core.commands.length;

      await _rename(tester, 'Home', 'Work');

      expect(find.text('"Work" already exists'), findsOneWidget);
      expect(find.textContaining('core-words'), findsNothing);
      check(
        tester.widget<TextField>(_renameField).controller!.text,
      ).equals('Work');
      check(labels.core.commands.skip(from)).deepEquals([
        const Command.renameLabel(labelId: 'l-home', name: 'Work'),
      ]);
    });

    testWidgets('a create refused as in use keeps what was typed', (
      tester,
    ) async {
      final labels = _Labels([_work])
        ..refuseNext = const Failure.labelNameInUse(
          name: 'core-words',
          labelId: 'label-core',
        );
      await _pump(tester, labels.core);

      await _create(tester, 'work');

      expect(find.text('"work" already exists'), findsOneWidget);
      check(
        tester.widget<TextField>(_createField).controller!.text,
      ).equals('work');
    });

    testWidgets('an empty create closes the row and sends nothing', (
      tester,
    ) async {
      final labels = _Labels([_work]);
      await _pump(tester, labels.core, creating: true);
      final from = labels.core.commands.length;

      await tester.tap(find.byTooltip('Create'));
      await tester.pumpAndSettle();

      check(labels.core.commands.skip(from)).isEmpty();
      expect(find.byTooltip('Create'), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('a blank name the core refuses has its own sentence', (
      tester,
    ) async {
      final labels = _Labels([_work])
        ..refuseNext = const Failure.labelNameEmpty();
      await _pump(tester, labels.core, creating: true);
      final from = labels.core.commands.length;

      await _create(tester, '  ');

      check(
        labels.writesSince(from),
      ).deepEquals([const Command.createLabel(name: '  ')]);
      expect(find.text('A label needs a name.'), findsOneWidget);
    });

    testWidgets('a label gone elsewhere has its own sentence, and its row '
        'closes on a fresh read', (tester) async {
      final labels = _Labels([_work, _home])
        ..refuseNext = const Failure.noSuchLabel(labelId: 'core-words');
      await _pump(tester, labels.core);
      labels.labels = [_work];

      await _rename(tester, 'Home', 'House');

      expect(find.text('That label is no longer there.'), findsOneWidget);
      expect(find.textContaining('core-words'), findsNothing);
      expect(_renameField, findsNothing);
      expect(find.text('Home'), findsNothing);
    });

    testWidgets('a label restored elsewhere is not deleted forever, and '
        'is drawn among the labels in use', (tester) async {
      final labels = _Labels([_work, _old]);
      await _pump(tester, labels.core);
      labels.labels = [
        _work,
        const Label(id: 'l-old', name: 'Old', trashed: false, aliases: []),
      ];

      await tester.tap(find.bySemanticsLabel('Delete Old forever'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Delete forever'));
      await tester.pumpAndSettle();

      expect(
        find.text('Restored on another device — not deleted.'),
        findsOneWidget,
      );
      expect(find.bySemanticsLabel('Rename Old'), findsOneWidget);
      expect(find.bySemanticsLabel('Delete Old forever'), findsNothing);
    });

    testWidgets('anything else is one sentence of this screen\'s', (
      tester,
    ) async {
      final labels = _Labels([_old])
        ..refuseNext = const Failure.internal(message: 'core-words');
      await _pump(tester, labels.core);

      await tester.tap(find.bySemanticsLabel('Restore Old'));
      await tester.pumpAndSettle();

      expect(
        find.text('Your labels could not be changed. Try again.'),
        findsOneWidget,
      );
      expect(find.textContaining('core-words'), findsNothing);
    });

    testWidgets('a core that answers nothing is said', (tester) async {
      final labels = _Labels([_old])..gone = true;
      await _pump(tester, labels.core);

      await tester.tap(find.bySemanticsLabel('Restore Old'));
      await tester.pumpAndSettle();

      expect(
        find.text('The app could not reach its own core. Try again.'),
        findsOneWidget,
      );
    });
  });

  group('one tap, one send', () {
    testWidgets('a second tap on Restore while the first is out sends '
        'nothing more', (tester) async {
      final labels = _Labels([_old])
        ..refuseNext = const Failure.internal(message: 'x');
      final withheld = _Withholding(
        labels.core,
        (command) => command is Command_RestoreLabel,
      );
      await _pump(tester, withheld);
      final from = labels.core.commands.length;

      // The second tap lands before the screen has redrawn, on a button
      // still drawn on: the guard in the handler is what stops it.
      await tester.tap(find.bySemanticsLabel('Restore Old'));
      await tester.tap(find.bySemanticsLabel('Restore Old'));
      await tester.pump();
      final buttons = tester.widgetList<IconButton>(
        find.descendant(
          of: find.byKey(const ValueKey('deleted-l-old')),
          matching: find.byType(IconButton),
        ),
      );
      check(buttons.every((button) => button.onPressed == null)).isTrue();
      await tester.tap(find.bySemanticsLabel('Restore Old'));
      await tester.pump();

      check(
        labels.core.commands.skip(from).whereType<Command_RestoreLabel>(),
      ).length.equals(1);
      withheld.release();
      await tester.pumpAndSettle();
    });
  });

  group('the screen going', () {
    for (final what in ['a create', 'a re-read']) {
      testWidgets('$what that lands after it touches nothing', (tester) async {
        final labels = _Labels([_work]);
        var armed = false;
        final withheld = _Withholding(
          labels.core,
          (command) =>
              armed &&
              (what == 'a create'
                  ? command is Command_CreateLabel
                  : command is Command_Labels),
        );
        await _pump(tester, withheld, creating: true);
        armed = true;

        await tester.enterText(_createField, 'Errands');
        await tester.tap(find.byTooltip('Create'));
        await tester.pump();
        await tester.pumpWidget(const SizedBox.shrink());
        withheld.release();
        await tester.pumpAndSettle();

        check(tester.takeException()).isNull();
      });
    }

    testWidgets('a Labels refused after it touches nothing', (tester) async {
      final core = FakeCoreClient(
        answering: (command) =>
            const Reply.refused(failure: Failure.internal(message: 'x')),
      );
      final withheld = _Withholding(core, (command) => true);
      // Pumped once: the spinner the screen draws while it waits never
      // settles.
      await tester.pumpWidget(
        MaterialApp(home: LabelsScreen.edit(core: withheld)),
      );

      await _goAndRelease(tester, withheld);
    });

    testWidgets('a label gone elsewhere, answered after it, reads nothing '
        'more', (tester) async {
      final labels = _Labels([_work])
        ..refuseNext = const Failure.noSuchLabel(labelId: 'l-work');
      var armed = false;
      final withheld = _Withholding(
        labels.core,
        (command) => armed && command is Command_RenameLabel,
      );
      await _pump(tester, withheld);
      armed = true;
      await _openRename(tester, 'Work');
      await tester.enterText(_renameField, 'Job');
      await tester.tap(find.byTooltip('Done'));
      final from = labels.core.commands.length;

      await _goAndRelease(tester, withheld);

      check(labels.core.commands.skip(from)).isEmpty();
    });

    testWidgets('a rename taken after it touches nothing', (tester) async {
      final labels = _Labels([_work]);
      final withheld = _Withholding(
        labels.core,
        (command) => command is Command_RenameLabel,
      );
      await _pump(tester, withheld);
      await _openRename(tester, 'Work');
      await tester.enterText(_renameField, 'Job');
      await tester.tap(find.byTooltip('Done'));

      await _goAndRelease(tester, withheld);
    });

    testWidgets('a trash taken after it touches nothing', (tester) async {
      final labels = _Labels([_work]);
      final withheld = _Withholding(
        labels.core,
        (command) => command is Command_TrashLabel,
      );
      await _pump(tester, withheld);
      await _openRename(tester, 'Work');
      await tester.tap(find.byTooltip('Delete'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Delete'));

      await _goAndRelease(tester, withheld);
    });

    testWidgets('a trash confirmed after it sends nothing', (tester) async {
      final labels = _Labels([_work]);
      await _pumpPushed(tester, labels.core);
      await _openRename(tester, 'Work');
      await tester.tap(find.byTooltip('Delete'));
      await tester.pumpAndSettle();
      final from = labels.core.commands.length;

      await _removeTheScreen(tester);
      await tester.tap(find.widgetWithText(TextButton, 'Delete'));
      await tester.pumpAndSettle();

      check(labels.core.commands.skip(from)).isEmpty();
      check(tester.takeException()).isNull();
    });

    testWidgets('a purge confirmed after it sends nothing', (tester) async {
      final labels = _Labels([_old]);
      await _pumpPushed(tester, labels.core);
      await tester.tap(find.bySemanticsLabel('Delete Old forever'));
      await tester.pumpAndSettle();
      final from = labels.core.commands.length;

      await _removeTheScreen(tester);
      await tester.tap(find.widgetWithText(TextButton, 'Delete forever'));
      await tester.pumpAndSettle();

      check(labels.core.commands.skip(from)).isEmpty();
      check(tester.takeException()).isNull();
    });

    testWidgets('a refusal that lands after it says nothing', (tester) async {
      final labels = _Labels([_old])
        ..refuseNext = const Failure.internal(message: 'x');
      final withheld = _Withholding(
        labels.core,
        (command) => command is Command_RestoreLabel,
      );
      await _pump(tester, withheld);

      await tester.tap(find.bySemanticsLabel('Restore Old'));
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());
      withheld.release();
      await tester.pumpAndSettle();

      check(tester.takeException()).isNull();
    });
  });
}
