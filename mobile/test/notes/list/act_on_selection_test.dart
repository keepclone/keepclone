import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/core_client.dart';
import 'package:keepclone/notes/list/act_on_selection.dart';

void main() {
  test('every note is sent once, in order', () async {
    final sent = <String>[];

    final outcome = await actOnEach(['a', 'b', 'c'], (noteId) async {
      sent.add(noteId);
    });

    check(sent).deepEquals(['a', 'b', 'c']);
    check(outcome.applied).deepEquals(['a', 'b', 'c']);
    check(outcome.isClean).isTrue();
  });

  test(
    'a refusal is one note\'s outcome and the rest are still sent',
    () async {
      final sent = <String>[];

      final outcome = await actOnEach(['a', 'b', 'c'], (noteId) async {
        sent.add(noteId);
        if (noteId == 'b') {
          throw const CoreRefused(Failure.noSuchNote(noteId: 'b'));
        }
      });

      check(sent).deepEquals(['a', 'b', 'c']);
      check(outcome.applied).deepEquals(['a', 'c']);
      check(outcome.refused.keys).deepEquals(['b']);
      check(outcome.refused['b']).isA<Failure_NoSuchNote>();
    },
  );

  test('a core that answers nothing is thrown, not counted', () async {
    await check(
      actOnEach(['a'], (_) async => throw StateError('the core is gone')),
    ).throws<StateError>();
  });
}
