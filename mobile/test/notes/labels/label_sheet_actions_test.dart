import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/notes/labels/label_sheet_actions.dart';

import '../../support/fake_core_client.dart';

const _work = CarriedLabel(
  id: 'l-work',
  name: 'Work',
  coverage: LabelCoverage.all,
);
const _home = CarriedLabel(
  id: 'l-home',
  name: 'Home',
  coverage: LabelCoverage.some,
);
const _ideas = CarriedLabel(
  id: 'l-ideas',
  name: 'Ideas',
  coverage: LabelCoverage.none,
);

/// Actions over notes a, b and c, on a core that answers [answer] and
/// otherwise the three labels, and every write applied.
({FakeCoreClient core, LabelSheetActions actions}) _over({
  Reply? Function(Command command)? answer,
}) {
  final core = FakeCoreClient(
    answering: (command) =>
        answer?.call(command) ??
        switch (command) {
          Command_LabelsCarried() => const Reply.labelsCarried(
            labels: [_work, _home, _ideas],
          ),
          Command_CreateLabel() => const Reply.labelCreated(labelId: 'l-new'),
          _ => FakeCoreClient.plainly(command),
        },
  );
  final actions = LabelSheetActions(core: core, noteIds: const ['a', 'b', 'c']);
  return (core: core, actions: actions);
}

const _refused = Reply.refused(failure: Failure.noSuchNote(noteId: 'x'));

/// What the bridge fails a command with once the core is gone.
const _stopped = CoreUnavailable(
  kind: CoreUnavailableKind.stopped,
  message: 'the core is gone',
);

/// A batch every note of which the core refused with [failure].
Reply _everyNoteRefused(Failure failure) => Reply.actedOnNotes(
  applied: const [],
  refused: [
    for (final noteId in ['a', 'b', 'c'])
      NoteRefusal(noteId: noteId, failure: failure),
  ],
);

/// The one batch the sheet sent.
Command _batch(FakeCoreClient core) =>
    core.commands.whereType<Command_ActOnNotes>().single;

void main() {
  test('the read asks which labels exactly its notes carry', () async {
    final (:core, :actions) = _over();

    check(await actions.read()).deepEquals([_work, _home, _ideas]);
    check(
      core.lastCommand,
    ).equals(const Command.labelsCarried(noteIds: ['a', 'b', 'c']));
  });

  test('a match sends the text as typed and answers the ids the core '
      'matched', () async {
    final (:core, :actions) = _over(
      answer: (command) => command is Command_LabelsMatching
          ? const Reply.labels(
              labels: [
                Label(
                  id: 'l-zurich',
                  name: 'Zürich',
                  trashed: false,
                  aliases: [],
                ),
              ],
            )
          : null,
    );

    check(await actions.matching('zurich')).deepEquals({'l-zurich'});
    check(
      core.lastCommand,
    ).equals(const Command.labelsMatching(query: 'zurich'));
  });

  test('a refused match throws as the seam does', () async {
    final (core: _, :actions) = _over(
      answer: (command) => command is Command_LabelsMatching ? _refused : null,
    );

    await check(actions.matching('zurich')).throws<CoreRefused>();
  });

  test('a label every note carries comes off, and the marks are read '
      'again', () async {
    final (:core, :actions) = _over();

    final answer = await actions.apply(_work);

    check(_batch(core)).equals(
      const Command.actOnNotes(
        noteIds: ['a', 'b', 'c'],
        action: NoteAction.removeLabel(labelId: 'l-work'),
      ),
    );
    check(core.lastCommand).isA<Command_LabelsCarried>();
    check(answer.labels).isNotNull().deepEquals([_work, _home, _ideas]);
    check(answer.sentence).isNull();
  });

  test('a label some or none carry goes on every note', () async {
    for (final label in [_home, _ideas]) {
      final (:core, :actions) = _over();

      await actions.apply(label);

      check(_batch(core)).equals(
        Command.actOnNotes(
          noteIds: const ['a', 'b', 'c'],
          action: NoteAction.addLabel(labelId: label.id),
        ),
      );
    }
  });

  test('refusals are counted in one sentence, and the marks still read', () {
    final (:core, :actions) = _over(
      answer: (command) => command is Command_ActOnNotes
          ? _everyNoteRefused(const Failure.noSuchNote(noteId: 'x'))
          : null,
    );

    return actions.apply(_work).then((answer) {
      check(
        answer.sentence,
      ).equals('3 notes could not be unlabelled. Try again.');
      check(answer.labels).isNotNull();
      check(core.lastCommand).isA<Command_LabelsCarried>();
    });
  });

  test('a batch the core refused whole counts every note it named', () async {
    final (core: _, :actions) = _over(
      answer: (command) => command is Command_ActOnNotes
          ? const Reply.refused(failure: Failure.accountNotOpen())
          : null,
    );

    final answer = await actions.apply(_ideas);

    check(answer.sentence).equals('3 notes could not be labelled. Try again.');
  });

  test('signed out and a full account get their own sentence', () async {
    for (final (failure, sentence) in [
      (
        const Failure.signedOut(),
        'This device is no longer signed in to the account.',
      ),
      (
        const Failure.accountFull(),
        'This account is full. Empty the trash, or remove some pictures.',
      ),
    ]) {
      final (core: _, :actions) = _over(
        answer: (command) =>
            command is Command_ActOnNotes ? _everyNoteRefused(failure) : null,
      );

      check((await actions.apply(_ideas)).sentence).equals(sentence);
    }
  });

  test('a read that fails after a write keeps the last marks and says so', () {
    final (core: _, :actions) = _over(
      answer: (command) => command is Command_LabelsCarried ? _refused : null,
    );

    return actions.apply(_ideas).then((answer) {
      check(answer.labels).isNull();
      check(answer.sentence).equals('The labels could not be read. Try again.');
    });
  });

  test('a core that answers nothing is said, and nothing is read', () async {
    final (:core, :actions) = _over(
      answer: (command) =>
          command is Command_ActOnNotes ? throw _stopped : null,
    );

    final answer = await actions.apply(_ideas);

    check(
      answer.sentence,
    ).equals('The app could not reach its own core. Try again.');
    check(core.commands.whereType<Command_LabelsCarried>()).isEmpty();
  });

  test('a create sends the name as typed, then labels every note with the '
      'id it answered', () async {
    final (:core, :actions) = _over();

    final answer = await actions.create(' Errands ');

    check(
      core.commands.whereType<Command_CreateLabel>().single.name,
    ).equals(' Errands ');
    check(_batch(core)).equals(
      const Command.actOnNotes(
        noteIds: ['a', 'b', 'c'],
        action: NoteAction.addLabel(labelId: 'l-new'),
      ),
    );
    check(core.lastCommand).isA<Command_LabelsCarried>();
    check(answer.created).isTrue();
  });

  test('a name in use is said with what was typed, and nothing follows', () {
    final (:core, :actions) = _over(
      answer: (command) => command is Command_CreateLabel
          ? const Reply.refused(
              failure: Failure.labelNameInUse(
                name: 'Straße',
                labelId: 'label-strasse',
              ),
            )
          : null,
    );

    return actions.create('strasse').then((answer) {
      check(answer.sentence).equals('"strasse" already exists');
      check(answer.created).isFalse();
      check(answer.labels).isNull();
      check(core.lastCommand).isA<Command_CreateLabel>();
    });
  });

  test('a blank name is the core\'s to refuse, in the labels screen\'s '
      'words', () async {
    final (core: _, :actions) = _over(
      answer: (command) => command is Command_CreateLabel
          ? const Reply.refused(failure: Failure.labelNameEmpty())
          : null,
    );

    check(
      (await actions.create('  ')).sentence,
    ).equals('A label needs a name.');
  });

  test('a failed read says the core\'s refusal in the sheet\'s words', () {
    check(
      LabelSheetActions.readRefused(const CoreRefused(Failure.signedOut())),
    ).equals('This device is no longer signed in to the account.');
    check(
      LabelSheetActions.readRefused(
        const CoreRefused(Failure.internal(message: 'secret')),
      ),
    ).equals('The labels could not be read. Try again.');
    check(
      LabelSheetActions.readRefused(_stopped),
    ).equals('The app could not reach its own core. Try again.');
  });
}
