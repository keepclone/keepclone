import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/domain/attachable_image.dart';
import 'package:keepclone/sync/domain/blob_service.dart';

/// A real PNG of exactly [width] by [height], encoded by the same engine that
/// will later be asked to draw one.
///
/// Drawn rather than embedded as a literal, so the test's expected dimensions
/// and the picture's actual ones cannot drift apart.
Future<Uint8List> aPng({required int width, required int height}) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Paint()..color = const ui.Color(0xFF336699),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  picture.dispose();
  image.dispose();
  return data!.buffer.asUint8List();
}

void main() {
  // `ImageDescriptor` is the engine's, so the binding has to exist before
  // anything is measured.
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a picture is described by its own bytes', () async {
    final bytes = await aPng(width: 40, height: 30);

    final image = await AttachableImage.from(bytes);

    check(image.mime).equals('image/png');
    check(image.width).equals(40);
    check(image.height).equals(30);
    check(image.bytes).identicalTo(bytes);
  });

  test('a picture over the cap is refused without being decoded', () async {
    // Not a picture at all: were the size not the first question, these bytes
    // would come back refused for being undrawable instead.
    final tooBig = Uint8List(BlobService.maxPlaintextBytes + 1);

    await check(AttachableImage.from(tooBig)).throws<ImageRefused>((it) {
      it
          .has((refusal) => refusal.reason, 'reason')
          .equals(ImageRefusal.tooLarge);
    });
  });

  test('bytes of a type this client cannot draw are refused', () async {
    // The leading bytes of a HEIC, which an Android gallery hands over as
    // readily as a JPEG and which Flutter has no decoder for.
    final heic = Uint8List.fromList([
      0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, //
      0x68, 0x65, 0x69, 0x63, 0x00, 0x00, 0x00, 0x00,
    ]);

    await check(AttachableImage.from(heic)).throws<ImageRefused>((it) {
      it
          .has((refusal) => refusal.reason, 'reason')
          .equals(ImageRefusal.cannotBeDrawn);
    });
  });

  test('bytes that claim to be a picture and are not are refused', () async {
    final bytes = await aPng(width: 8, height: 8);
    // The signature stands and the pixels are gone: the sniff passes, and
    // measuring it is what catches it.
    final truncated = Uint8List.fromList(bytes.sublist(0, 20));

    await check(AttachableImage.from(truncated)).throws<ImageRefused>((it) {
      it
          .has((refusal) => refusal.reason, 'reason')
          .equals(ImageRefusal.cannotBeDrawn);
    });
  });

  // The web build cannot read a header: `ImageDescriptor` answers `width` and
  // `height` with `UnsupportedError` there, so a browser measures a decoded
  // frame instead. Nothing on this machine runs that branch — `kIsWeb` is
  // false under `flutter test` — so it is driven directly, which is the only
  // way a green suite can mean anything about the browser.
  group('measuring the way a browser has to', () {
    test('gives the picture its own size', () async {
      final bytes = await aPng(width: 40, height: 30);

      final size = await AttachableImage.measureByDecoding(bytes);

      check(size.width).equals(40);
      check(size.height).equals(30);
    });

    test('refuses bytes that do not decode', () async {
      final bytes = await aPng(width: 8, height: 8);
      final truncated = Uint8List.fromList(bytes.sublist(0, 20));

      await check(
        AttachableImage.measureByDecoding(truncated),
      ).throws<ImageRefused>((it) {
        it
            .has((refusal) => refusal.reason, 'reason')
            .equals(ImageRefusal.cannotBeDrawn);
      });
    });

    test('agrees with the header read on the same picture', () async {
      final bytes = await aPng(width: 23, height: 71);

      final decoded = await AttachableImage.measureByDecoding(bytes);
      final described = await AttachableImage.from(bytes);

      check(decoded.width).equals(described.width);
      check(decoded.height).equals(described.height);
    });
  });
}
