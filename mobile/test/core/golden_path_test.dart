import 'package:checks/checks.dart';
import 'package:flutter/material.dart' hide Card;
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/core/core_editor.dart';
import 'package:keepclone/core/core_notes.dart';
import 'package:keepclone/core/core_views.dart';

import '../support/core_harness.dart';
import '../support/fake_core_client.dart';
import '../support/golden_path.dart';

/// A widget driving the golden path over the fake, which answers from
/// the file `core/crates/keepclone-core/tests/golden_path.rs` replays
/// through a real `Session`.
///
/// It is a probe and not a screen: the list, the editor and everything
/// around them are `F111` through `F116`. What it proves is that the
/// typed surface in `mobile/lib/core/` drives the core's own golden path
/// with no core library in the process.
void main() {
  test('the fixture is readable from where the shell runs', () {
    check(GoldenPath.read('typing').steps).isNotEmpty();
  });

  test('every step of every walk decodes', () {
    final walks = GoldenPath.walks();

    final steps = [for (final walk in walks) ...GoldenPath.read(walk).steps];

    check(walks).deepEquals([
      'checklist',
      'labels',
      'pictures',
      'sync',
      'trash',
      'typing',
    ]);
    check(steps).isNotEmpty();
  });

  test('a recorded reply is taken by its step\'s name, without the steps '
      'before it', () {
    final walk = GoldenPath.read('typing');

    final reply = walk.reply('marksOnTheBoldWord');

    check(
      reply,
    ).equals(const Reply.marksOn(bold: true, italic: false, underline: false));
  });

  test('a name no step has is refused, naming it', () {
    final walk = GoldenPath.read('typing');

    check(() => walk.reply('noSuchStep'))
        .throws<StateError>()
        .has((error) => error.message, 'message')
        .contains('noSuchStep');
  });

  testWidgets('a probe drives the golden path over the fake', (tester) async {
    final harness = CoreHarness(
      core: FakeCoreClient.replaying(GoldenPath.read('typing')),
    );

    await harness.pump(tester, (core) => _Probe(core: core));
    await tester.pumpAndSettle();

    expect(find.text('Shopping'), findsOneWidget);
    expect(find.text('milk'), findsOneWidget);
    check(harness.core.commands).length.equals(10);
  });

  testWidgets('an event of a command arrives before its reply', (tester) async {
    final core = FakeCoreClient.replaying(GoldenPath.read('typing'));
    final seen = <CoreEvent>[];
    core.events.listen(seen.add);
    addTearDown(core.close);

    await core.openView(
      sort: const ViewSort.lastEdited(oldestFirst: false),
      filter: const ViewFilter.notes(),
    );
    await core.viewCount('view');
    final sent = core.send(const Command.createNote());
    await sent.reply;

    check(seen.whereType<CoreEvent_ViewChanged>()).isNotEmpty();
    check(seen.first)
        .isA<CoreEvent_ViewChanged>()
        .has((event) => event.origin, 'origin')
        .equals(Origin.local(commandId: sent.commandId));
  });

  test('a replayed pass answers first, and raises its events up to '
      'passFinished after the reply, as the binding does', () async {
    final walk = GoldenPath.read('sync');
    final core = FakeCoreClient.replaying(walk);
    addTearDown(core.close);
    await core.openView(
      sort: const ViewSort.lastEdited(oldestFirst: false),
      filter: const ViewFilter.notes(),
    );
    final seen = <CoreEvent>[];
    core.events.listen(seen.add);

    final reply = await core.send(const Command.syncPass()).reply;
    await _microtasksDrained();
    final byTheReply = List.of(seen);
    await pumpEventQueue();

    final pass = walk.steps[1];
    check(reply).equals(const Reply.accepted());
    check(pass.eventsAfterReply.last).isA<CoreEvent_PassFinished>();
    check(byTheReply).deepEquals(pass.events);
    check(seen).deepEquals([...pass.events, ...pass.eventsAfterReply]);
  });

  testWidgets('a shell that leaves the path is told which step it is on', (
    tester,
  ) async {
    final core = FakeCoreClient.replaying(GoldenPath.read('typing'));
    addTearDown(core.close);

    check(() => core.send(const Command.createNote()))
        .throws<StateError>()
        .has((error) => error.message, 'message')
        .contains('the golden path expects');
  });
}

/// Every microtask queued so far, and those they queue, run — and no
/// timer: what a listener has heard by then arrived with the reply, not
/// after it.
Future<void> _microtasksDrained() async {
  for (var turn = 0; turn < 100; turn++) {
    await Future<void>.value();
  }
}

class _Probe extends StatefulWidget {
  const _Probe({required this.core});

  final CoreClient core;

  @override
  State<_Probe> createState() => _ProbeState();
}

class _ProbeState extends State<_Probe> {
  List<Card>? _cards;
  Note? _note;
  Object? _went;

  @override
  void initState() {
    super.initState();
    _walk();
  }

  Future<void> _walk() async {
    try {
      final core = widget.core;
      final viewId = await core.openView(
        sort: const ViewSort.lastEdited(oldestFirst: false),
        filter: const ViewFilter.notes(),
      );
      await core.viewCount(viewId);
      final noteId = await core.createNote();
      await core.openNote(noteId);
      // The note was opened in the step before, so nothing has landed
      // in it that this shell has not drawn.
      await core.edit(
        noteId: noteId,
        operation: const Operation.titleInsert(at: 0, text: 'Shopping'),
        view: 0,
      );
      await core.edit(
        noteId: noteId,
        operation: const Operation.insertText(at: 0, text: 'milk'),
        view: 0,
      );
      final note = await core.note(noteId);
      final cards = await core.viewWindow(viewId: viewId, offset: 0, count: 10);
      await core.closeNote(noteId);
      await core.closeView(viewId);
      if (mounted) {
        setState(() {
          _note = note;
          _cards = cards;
        });
      }
    } on Object catch (went) {
      if (mounted) {
        setState(() => _went = went);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final went = _went;
    if (went != null) {
      return Center(child: Text('$went'));
    }
    final cards = _cards;
    if (cards == null) {
      return const Center(child: Text('walking'));
    }
    return Scaffold(
      body: ListView(
        children: [
          for (final card in cards)
            ListTile(
              title: Text(card.title),
              subtitle: Text(
                card.preview.lines
                    .expand((line) => line.runs)
                    .map((run) => run.text)
                    .join(),
              ),
            ),
          Text('the note reads ${_note?.title}'),
        ],
      ),
    );
  }
}
