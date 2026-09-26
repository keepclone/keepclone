import 'dart:typed_data';

import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/notes/pictures/attach_pictures.dart';
import 'package:keepclone/notes/pictures/picking/picked_picture.dart';
import 'package:logging/logging.dart';

PickedPicture _picture(int number) => PickedPicture(
  bytes: Uint8List.fromList([number]),
  width: 400,
  height: 300,
  mime: 'image/jpeg',
);

const _tooManyBytes = Failure.pictureTooLarge(
  sizeBytes: 20000000,
  limitBytes: 10000000,
);
const _tooManyPixels = Failure.pictureTooManyPixels(
  pixels: 100000000,
  limitPixels: 67108864,
);
const _unreadable = Failure.pictureUnreadable(reason: 'no frame');

/// The core as the loop sees it: each picture answered in turn with the
/// next refusal written here, null for one that went on.
final class _Core {
  _Core([this.answers = const []]);

  final List<Failure?> answers;
  final attached = <PickedPicture>[];

  Future<Failure?> attach(PickedPicture picture) async {
    attached.add(picture);
    final index = attached.length - 1;
    return index < answers.length ? answers[index] : null;
  }
}

void main() {
  test('a pick that all went on says nothing', () async {
    final core = _Core();

    final said = await attachPictures([_picture(1), _picture(2)], core.attach);

    check(said).isNull();
    check(core.attached).length.equals(2);
  });

  test('a picture the decoder could not read is refused before the core '
      'is asked', () async {
    final core = _Core();

    final said = await attachPictures([const UnreadablePicture()], core.attach);

    check(core.attached).isEmpty();
    check(said).equals('That picture is in a format this app cannot show.');
  });

  test('a picture over the byte cap says it is too large', () async {
    final said = await attachPictures([
      _picture(1),
    ], _Core([_tooManyBytes]).attach);

    check(said).equals('That picture is too large to attach.');
  });

  test('a picture over the pixel cap says it is too large', () async {
    final said = await attachPictures([
      _picture(1),
    ], _Core([_tooManyPixels]).attach);

    check(said).equals('That picture is too large to attach.');
  });

  test('a picture the core reads nothing in says it cannot be shown', () async {
    final said = await attachPictures([
      _picture(1),
    ], _Core([_unreadable]).attach);

    check(said).equals('That picture is in a format this app cannot show.');
  });

  test('one refusal does not cost the pictures beside it', () async {
    final core = _Core([null, _tooManyBytes, null]);

    final said = await attachPictures([
      _picture(1),
      _picture(2),
      _picture(3),
    ], core.attach);

    check(core.attached.map((each) => each.bytes.single)).deepEquals([1, 2, 3]);
    check(said).equals('That picture is too large to attach.');
  });

  test('refusals for one reason are counted and named', () async {
    final said = await attachPictures([
      _picture(1),
      _picture(2),
    ], _Core([_tooManyBytes, _tooManyPixels]).attach);

    check(said).equals('2 pictures are too large to attach.');
  });

  test('refusals for different reasons are counted and not named', () async {
    final said = await attachPictures([
      const UnreadablePicture(),
      _picture(2),
    ], _Core([_tooManyBytes]).attach);

    check(said).equals('2 pictures could not be attached.');
  });

  test('a session refusal is not said to be about the picture', () async {
    final said = await attachPictures(
      [_picture(1)],
      _Core([
        const Failure.viewOutOfDate(noteId: 'n', view: 3, held: 4),
      ]).attach,
    );

    check(said).equals('That picture could not be attached.');
  });

  test('an attach that throws still leaves the next one to go on', () async {
    final attached = <int>[];
    Future<Failure?> attach(PickedPicture picture) async {
      if (picture.bytes.single == 1) throw StateError('closed');
      attached.add(picture.bytes.single);
      return null;
    }

    final said = await attachPictures([_picture(1), _picture(2)], attach);

    check(attached).deepEquals([2]);
    check(said).equals('That picture could not be attached.');
  });

  test('a picture the note does not take is neither counted nor logged, '
      'and the next is still tried', () async {
    final records = <LogRecord>[];
    final listening = Logger.root.onRecord.listen(records.add);
    addTearDown(listening.cancel);
    final tried = <int>[];
    Future<Failure?> attach(PickedPicture picture) async {
      tried.add(picture.bytes.single);
      if (picture.bytes.single == 1) throw const NoteTakesNoPictures();
      return null;
    }

    final said = await attachPictures([_picture(1), _picture(2)], attach);

    check(tried).deepEquals([1, 2]);
    check(said).isNull();
    check(records).isEmpty();
  });

  test(
    'an attach that throws is logged as severe, with what it threw',
    () async {
      final records = <LogRecord>[];
      final listening = Logger.root.onRecord.listen(records.add);
      addTearDown(listening.cancel);
      final thrown = StateError('closed');

      await attachPictures([_picture(1)], (_) async => throw thrown);

      final record = records.single;
      check(record.loggerName).equals('attachPictures');
      check(record.level).equals(Level.SEVERE);
      check(record.message).equals('could not attach a picture');
      check(record.error).identicalTo(thrown);
      check(record.stackTrace).isNotNull();
    },
  );
}
