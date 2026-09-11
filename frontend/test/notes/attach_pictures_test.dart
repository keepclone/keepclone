import 'dart:typed_data';

import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/domain/attachable_image.dart';
import 'package:keepclone/notes/presentation/note_editor/attach_pictures.dart';

/// A picture as the picker would have handed it over, told apart by its first
/// byte.
Uint8List picture(int mark) => Uint8List.fromList([mark]);

void main() {
  test('every picture a pick handed over goes on the note', () async {
    final attached = <int>[];

    final said = await attachPictures([
      picture(1),
      picture(2),
      picture(3),
    ], (bytes) async => attached.add(bytes.first));

    check(attached).deepEquals([1, 2, 3]);
    check(said).isNull();
  });

  test(
    'one refusal in the middle of a pick does not cost the others',
    () async {
      final attached = <int>[];

      final said = await attachPictures([picture(1), picture(2), picture(3)], (
        bytes,
      ) async {
        if (bytes.first == 2) {
          throw const ImageRefused(ImageRefusal.cannotBeDrawn);
        }
        attached.add(bytes.first);
      });

      check(attached).deepEquals([1, 3]);
      check(said).equals('That picture is in a format this app cannot show.');
    },
  );

  test('several refused for the same reason are one sentence', () async {
    final said = await attachPictures([
      picture(1),
      picture(2),
    ], (_) async => throw const ImageRefused(ImageRefusal.tooLarge));

    check(said).equals('2 pictures are too large to attach.');
  });

  test('a pick refused for two different reasons names neither', () async {
    // There is nothing to tell the user to do about a mixed pick, and a
    // sentence that named one of the two would be wrong about the other.
    var first = true;
    final said = await attachPictures([picture(1), picture(2)], (_) async {
      final reason = first ? ImageRefusal.tooLarge : ImageRefusal.cannotBeDrawn;
      first = false;
      throw ImageRefused(reason);
    });

    check(said).equals('2 pictures could not be attached.');
  });

  test(
    'a device that could not keep a picture says so without a reason',
    () async {
      // Not a judgement about the picture: the bytes were fine and this device
      // could not store them.
      final said = await attachPictures([
        picture(1),
      ], (_) async => throw StateError('no keys on this device'));

      check(said).equals('That picture could not be attached.');
    },
  );

  test('a pick nobody made says nothing at all', () async {
    check(await attachPictures(const [], (_) async {})).isNull();
  });
}
