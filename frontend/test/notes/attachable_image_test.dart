import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/domain/attachable_image.dart';
import 'package:keepclone/notes/domain/picture_size_native.dart';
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

/// A real PNG with its compressed pixels overwritten by zeroes.
///
/// The signature, the header chunk and every chunk boundary survive, so the
/// engine reads the size and hands back a codec, and decoding a frame is what
/// fails. That is the one path where a codec has been created and has to be
/// let go of, and the only way a test can stand on it.
Future<Uint8List> aPngWithUndecodablePixels() async {
  final bytes = await aPng(width: 40, height: 30);
  final pixels = _payloadOf(bytes, 'IDAT');
  bytes.fillRange(pixels.start, pixels.end, 0);
  return bytes;
}

/// A real PNG whose `IHDR` has been rewritten to claim [width] by [height].
///
/// Small on disk and enormous in pixels, which is the shape the pixel cap is
/// for: the picture these bytes claim to be would cost gigabytes, so the
/// only way to have one in a test is to never let anything decode it.
Future<Uint8List> aPngClaiming({
  required int width,
  required int height,
}) async {
  final bytes = await aPng(width: 8, height: 8);
  final header = _payloadOf(bytes, 'IHDR');
  _writeUint32(bytes, header.start, width);
  _writeUint32(bytes, header.start + 4, height);
  // The chunk's checksum covers its tag and its payload, and libpng refuses
  // a chunk whose checksum does not match rather than reading the size.
  _writeUint32(bytes, header.end, _crc32(bytes, header.start - 4, header.end));
  return bytes;
}

void _writeUint32(Uint8List bytes, int at, int value) {
  bytes[at] = (value >> 24) & 0xff;
  bytes[at + 1] = (value >> 16) & 0xff;
  bytes[at + 2] = (value >> 8) & 0xff;
  bytes[at + 3] = value & 0xff;
}

int _crc32(Uint8List bytes, int start, int end) {
  var crc = 0xffffffff;
  for (var at = start; at < end; at++) {
    crc ^= bytes[at];
    for (var bit = 0; bit < 8; bit++) {
      crc = (crc & 1) == 1 ? (crc >> 1) ^ 0xedb88320 : crc >> 1;
    }
  }
  return crc ^ 0xffffffff;
}

/// Where the payload of the first [tag] chunk sits.
///
/// A PNG is an eight-byte signature and then chunks: four bytes of length,
/// four of tag, the payload, and four of checksum.
({int start, int end}) _payloadOf(Uint8List png, String tag) {
  var at = 8;
  while (at + 8 <= png.length) {
    final length =
        png[at] << 24 | png[at + 1] << 16 | png[at + 2] << 8 | png[at + 3];
    if (String.fromCharCodes(png, at + 4, at + 8) == tag) {
      return (start: at + 8, end: at + 8 + length);
    }
    at += 12 + length;
  }
  throw StateError('this PNG has no $tag chunk');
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

  test('a picture too large in pixels to draw is refused', () async {
    // Two megabytes of PNG could carry this, and the frame it claims is
    // 1.6 GB. Nothing may decode it — the refusal has to come off the
    // header alone.
    final huge = await aPngClaiming(width: 20000, height: 20000);

    await check(AttachableImage.from(huge)).throws<ImageRefused>((it) {
      it
          .has((refusal) => refusal.reason, 'reason')
          .equals(ImageRefusal.tooLarge);
    });
  });

  test('a picture of exactly the pixel cap is still described', () async {
    // 8192 by 8192 is `maxPixels` to the pixel, so the cap is inclusive —
    // and these bytes cannot be decoded at that size either, which is the
    // second thing this asserts: measuring never decoded them.
    final atTheCap = await aPngClaiming(width: 8192, height: 8192);

    final image = await AttachableImage.from(atTheCap);

    check(image.width * image.height).equals(AttachableImage.maxPixels);
  });

  // Every engine but a browser's measures from the header;
  // `picture_size_native.dart` is what answers where one has no reader at
  // all. No engine this app ships on takes that branch, so it is driven
  // directly — the only way a green suite says anything about it.
  group('the fallback for an engine with no header reader', () {
    test('gives the picture its own size', () async {
      final bytes = await aPng(width: 40, height: 30);

      final size = await measurePictureSize(bytes, 'image/png');

      check(size.width).equals(40);
      check(size.height).equals(30);
    });

    test('refuses bytes that do not decode', () async {
      final bytes = await aPng(width: 8, height: 8);
      final truncated = Uint8List.fromList(bytes.sublist(0, 20));

      await check(
        measurePictureSize(truncated, 'image/png'),
      ).throws<ImageRefused>((it) {
        it
            .has((refusal) => refusal.reason, 'reason')
            .equals(ImageRefusal.cannotBeDrawn);
      });
    });

    test('refuses a picture that only fails once a codec exists', () async {
      final bytes = await aPngWithUndecodablePixels();
      // The premise: the engine accepts these bytes and gives back a codec.
      // Without it this test would be the one above under another name.
      (await ui.instantiateImageCodec(bytes)).dispose();

      await check(measurePictureSize(bytes, 'image/png')).throws<ImageRefused>((
        it,
      ) {
        it
            .has((refusal) => refusal.reason, 'reason')
            .equals(ImageRefusal.cannotBeDrawn);
      });
    });

    test('agrees with the header read on the same picture', () async {
      final bytes = await aPng(width: 23, height: 71);

      final decoded = await measurePictureSize(bytes, 'image/png');
      final described = await AttachableImage.from(bytes);

      check(decoded.width).equals(described.width);
      check(decoded.height).equals(described.height);
    });
  });
}
