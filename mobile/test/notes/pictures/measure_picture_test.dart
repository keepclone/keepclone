import 'dart:typed_data';

import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/pictures/picking/measure_picture.dart';
import 'package:keepclone/notes/pictures/picking/picked_picture.dart';

import 'picture_fixture.dart';

void main() {
  testWidgets('a picture is measured by the platform decoder', (tester) async {
    final measured = await tester.runAsync(
      () => measurePicture(threeByTwoPng, mime: 'image/png'),
    );

    check(measured).isA<PickedPicture>()
      ..has((picture) => picture.width, 'width').equals(3)
      ..has((picture) => picture.height, 'height').equals(2)
      ..has((picture) => picture.mime, 'mime').equals('image/png');
  });

  testWidgets('a photo stored on its side measures as it is seen', (
    tester,
  ) async {
    final measured = await tester.runAsync(
      () => measurePicture(sidewaysJpeg, mime: 'image/jpeg'),
    );

    check(measured).isA<PickedPicture>()
      ..has((picture) => picture.width, 'width').equals(2)
      ..has((picture) => picture.height, 'height').equals(6);
  });

  testWidgets('bytes the decoder finds no frame in are unreadable, not a '
      'throw', (tester) async {
    final measured = await tester.runAsync(
      () => measurePicture(
        Uint8List.fromList(const [1, 2, 3, 4]),
        mime: 'image/heic',
      ),
    );

    check(measured).isA<UnreadablePicture>();
  });
}
