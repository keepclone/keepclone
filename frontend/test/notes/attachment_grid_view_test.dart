import 'dart:async';
import 'dart:ui' as ui;

import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/crypto/crypto_suite.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/domain/note_attachment.dart';
import 'package:keepclone/notes/presentation/attachments/attachment_grid_plan.dart';
import 'package:keepclone/notes/presentation/attachments/attachment_grid_view.dart';
import 'package:keepclone/notes/presentation/attachments/attachment_tile.dart';
import 'package:keepclone/notes/presentation/attachments/blob_image.dart';
import 'package:keepclone/sync/data/blob_repository.dart';
import 'package:keepclone/sync/domain/blob_envelope.dart';
import 'package:keepclone/sync/domain/blob_service.dart';
import 'package:keepclone/sync/domain/blob_store.dart';
import 'package:keepclone/sync/domain/blob_transport.dart';

import '../support/test_blobs.dart';
import '../support/test_keys.dart';

const _width = 300.0;

NoteAttachment _picture(int number, {int width = 100, int height = 100}) =>
    NoteAttachment(
      ciphertextHash: '$number'.padLeft(64, 'd'),
      mime: 'image/png',
      width: width,
      height: height,
    );

/// A picture whose bytes are already decoded and on hand.
class _Arrived extends ImageProvider<Object> {
  _Arrived(this.image);

  final ui.Image image;

  @override
  Future<Object> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<Object>(this);

  @override
  ImageStreamCompleter loadImage(Object key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(
        SynchronousFuture(ImageInfo(image: image.clone())),
      );
}

/// A picture whose bytes are still on their way and never arrive.
class _OnItsWay extends ImageProvider<Object> {
  @override
  Future<Object> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<Object>(this);

  @override
  ImageStreamCompleter loadImage(Object key, ImageDecoderCallback decode) =>
      MultiFrameImageStreamCompleter(
        codec: Completer<ui.Codec>().future,
        scale: 1,
      );
}

/// A picture whose load ended in [error].
class _Failed extends ImageProvider<Object> {
  _Failed(this.error);

  final Object error;

  @override
  Future<Object> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<Object>(this);

  @override
  ImageStreamCompleter loadImage(Object key, ImageDecoderCallback decode) =>
      MultiFrameImageStreamCompleter(
        codec: Future<ui.Codec>.error(error),
        scale: 1,
      );
}

Widget _grid(
  AttachmentGridPlan plan, {
  required ImageProvider<Object> Function(int) imageFor,
  void Function(int)? onOpen,
}) => MaterialApp(
  home: Scaffold(
    // Unbounded on the vertical axis, so what is measured is the height the
    // grid asks for rather than the height a screen would give it: a note of
    // one tall screenshot is taller than a phone, on purpose.
    body: SingleChildScrollView(
      child: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: _width,
          child: AttachmentGridView(
            plan: plan,
            imageFor: imageFor,
            onOpen: onOpen,
          ),
        ),
      ),
    ),
  ),
);

/// A decoded picture, made on the real event loop because that is the only
/// place `decodeImageFromPixels` runs.
Future<ui.Image> decodedPicture(WidgetTester tester) async =>
    (await tester.runAsync(() => createTestImage(width: 40, height: 30)))!;

AttachmentGridPlan _planOf(List<NoteAttachment> attachments) =>
    AttachmentGridPlan.measure(attachments, width: _width);

void main() {
  group('the drawn boxes are the planned boxes', () {
    testWidgets('every tile is exactly the box the plan gave it', (
      tester,
    ) async {
      final plan = _planOf([
        _picture(1, width: 1600, height: 900),
        _picture(2, width: 100, height: 300),
        _picture(3),
        _picture(4, width: 1080, height: 2400),
      ]);
      await tester.pumpWidget(_grid(plan, imageFor: (_) => _OnItsWay()));

      final tiles = tester.widgetList<AttachmentTile>(
        find.byType(AttachmentTile),
      );
      for (final tile in tiles) {
        check(tester.getSize(find.byWidget(tile))).equals(tile.plan.size);
      }
    });

    testWidgets('and the grid is exactly as tall as the plan said', (
      tester,
    ) async {
      final plan = _planOf([
        for (var number = 1; number <= 5; number++) _picture(number),
      ]);
      await tester.pumpWidget(_grid(plan, imageFor: (_) => _OnItsWay()));

      check(
        tester.getSize(find.byType(AttachmentGridView)).height,
      ).equals(plan.height);
    });

    testWidgets('a row of three sums to exactly the width it was given', (
      tester,
    ) async {
      // A row over its width overflows by a fraction of a pixel, which draws
      // as a stripe and reads as nothing at all. `flutter_test` turns an
      // overflow into a failure, so this asserts by not failing -- and by
      // the arithmetic below, so it says which half was wrong.
      final plan = _planOf([
        _picture(1, width: 4000, height: 400),
        _picture(2, width: 100, height: 300),
        _picture(3, width: 1600, height: 900),
      ]);
      await tester.pumpWidget(_grid(plan, imageFor: (_) => _OnItsWay()));

      final row = plan.rows.single;
      var laidOut = 0.0;
      for (var index = 0; index < row.tiles.length; index++) {
        if (index > 0) laidOut += AttachmentGridGeometry.gap;
        laidOut += tester.getSize(find.byType(AttachmentTile).at(index)).width;
      }
      check(laidOut).equals(_width);
    });
  });

  group('the box does not move', () {
    testWidgets('a grid whose bytes have arrived is exactly as tall as one '
        'whose have not', (tester) async {
      final image = await decodedPicture(tester);
      final plan = _planOf([_picture(1, width: 400, height: 300)]);

      await tester.pumpWidget(_grid(plan, imageFor: (_) => _OnItsWay()));
      final waiting = tester.getSize(find.byType(AttachmentGridView));

      await tester.pumpWidget(_grid(plan, imageFor: (_) => _Arrived(image)));
      await tester.pump();

      check(tester.getSize(find.byType(AttachmentGridView))).equals(waiting);
    });

    testWidgets('and a tile that failed is exactly as tall as one that did '
        'not', (tester) async {
      final image = await decodedPicture(tester);
      final plan = _planOf([
        _picture(1, width: 400, height: 300),
        _picture(2, width: 100, height: 300),
      ]);

      await tester.pumpWidget(_grid(plan, imageFor: (_) => _Arrived(image)));
      await tester.pump();
      final drawn = tester.getSize(find.byType(AttachmentGridView));

      await tester.pumpWidget(
        _grid(plan, imageFor: (_) => _Failed(const BlobUnavailable('gone'))),
      );
      await tester.pump();

      check(tester.getSize(find.byType(AttachmentGridView))).equals(drawn);
    });
  });

  group('what a tile draws for each way a blob can fail', () {
    Future<void> pumpFailure(WidgetTester tester, Object error) async {
      await tester.pumpWidget(
        _grid(_planOf([_picture(1)]), imageFor: (_) => _Failed(error)),
      );
      await tester.pump();
    }

    Finder brokenGlyph() => find.byIcon(Icons.broken_image_outlined);

    testWidgets('a blob the account never stored draws broken', (tester) async {
      await pumpFailure(tester, const BlobUnavailable('never stored'));

      check(brokenGlyph().evaluate()).isNotEmpty();
    });

    testWidgets('while a blob a device deleted never does', (tester) async {
      // The note is drawn again without it a moment later; a broken tile in
      // between would tell the user about something they did not do here.
      await pumpFailure(tester, const BlobDeleted('deleted elsewhere'));

      check(brokenGlyph().evaluate()).isEmpty();
      check(find.byType(AttachmentTile).evaluate()).isNotEmpty();
    });

    testWidgets('and so do bytes that are not the ones the note named', (
      tester,
    ) async {
      // A server or a build being wrong rather than an account missing
      // something, so nothing about waiting fixes it.
      await pumpFailure(
        tester,
        const BlobAddressMismatch(expected: 'a', actual: 'b'),
      );

      check(brokenGlyph().evaluate()).isNotEmpty();
    });

    testWidgets('while a blob no key on this device opens keeps the '
        'placeholder', (tester) async {
      // A keyring arriving later opens it, and the account is entitled to
      // these bytes -- so this is a picture that has not arrived, not one
      // that is gone.
      await pumpFailure(tester, const DecryptionFailure('no key opens it'));

      check(brokenGlyph().evaluate()).isEmpty();
    });

    testWidgets('and so does a device with nobody signed in', (tester) async {
      await pumpFailure(tester, const NobodyIsSignedIn());

      check(brokenGlyph().evaluate()).isEmpty();
    });
  });

  group('a tile answers a tap only where there is something to open', () {
    testWidgets('the editor opens the viewer at the tile that was tapped', (
      tester,
    ) async {
      final opened = <int>[];
      final plan = _planOf([
        for (var number = 1; number <= 4; number++) _picture(number),
      ]);
      await tester.pumpWidget(
        _grid(plan, imageFor: (_) => _OnItsWay(), onOpen: opened.add),
      );

      await tester.tap(find.byType(AttachmentTile).at(2));

      check(opened).deepEquals([2]);
    });

    testWidgets('and a card, which passes none, has no tap target on a tile '
        'at all', (tester) async {
      // `F050` took the controls off a card: a tap anywhere on one opens the
      // note, and a tile that swallowed it would be a second destination.
      await tester.pumpWidget(
        _grid(_planOf([_picture(1)]), imageFor: (_) => _OnItsWay()),
      );

      check(
        find
            .descendant(
              of: find.byType(AttachmentTile),
              matching: find.byType(GestureDetector),
            )
            .evaluate(),
      ).isEmpty();
    });
  });

  group('the provider', () {
    late AppDatabase database;
    late InMemoryBlobBytes bytes;
    late BlobService service;

    setUp(() {
      database = AppDatabase(NativeDatabase.memory());
      bytes = InMemoryBlobBytes();
      service = BlobService(
        envelope: BlobEnvelope(suite: testSuite(), keyring: testKeyring()),
        store: BlobStore(repository: BlobRepository(database), bytes: bytes),
        transport: _ReachesNoServer(),
      );
    });

    tearDown(() => database.close());

    testWidgets('two tiles drawing one blob ask the pipeline once', (
      tester,
    ) async {
      // Flutter's own `ImageCache` dedups by the key the provider hands it,
      // which is the blob's address -- so the card, the editor and the
      // viewer share one decode. A wrong `==` costs memory rather than
      // correctness, which is why it needs a claim of its own.
      late String hash;
      var asked = 0;
      BlobService? pipeline() {
        asked++;
        return service;
      }

      await tester.runAsync(() async {
        hash = await service.attach(_onePixelPng);
        await tester.pumpWidget(
          MaterialApp(
            home: Row(
              children: [
                for (var copy = 0; copy < 2; copy++)
                  Image(image: BlobImage(hash, blobService: pipeline)),
              ],
            ),
          ),
        );
        // The decode is real work on a real event loop, which is what
        // `runAsync` is for.
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();

      check(asked).equals(1);
      check(tester.takeException()).isNull();
    });

    testWidgets('and the bytes it kept are the bytes it draws', (tester) async {
      late String hash;
      await tester.runAsync(() async {
        hash = await service.attach(_onePixelPng);
        await tester.pumpWidget(
          MaterialApp(
            home: Image(
              image: BlobImage(hash, blobService: () => service),
              width: 20,
              height: 20,
            ),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();

      final rendered = tester.renderObject<RenderImage>(find.byType(RawImage));
      check(rendered.image).isNotNull();
      check(tester.takeException()).isNull();
    });

    testWidgets('a picture the account says is deleted draws no glyph, and '
        'a redraw does not ask the account again', (tester) async {
      final transport = _AnswersDeleted();
      final store = BlobStore(
        repository: BlobRepository(database),
        bytes: bytes,
      );
      final pipeline = BlobService(
        envelope: BlobEnvelope(suite: testSuite(), keyring: testKeyring()),
        store: store,
        transport: transport,
      );
      final address = 'f' * 64;
      Widget drawn() => _grid(
        _planOf([_picture(1)]),
        imageFor: (_) => BlobImage(address, blobService: () => pipeline),
      );

      for (var draw = 0; draw < 2; draw++) {
        // A fresh cache each time, so the second draw is a second load and
        // only the pipeline's memory can spare it the download.
        imageCache.clear();
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(() async {
          await tester.pumpWidget(drawn());
          await Future<void>.delayed(const Duration(milliseconds: 50));
        });
        await tester.pump();

        check(find.byIcon(Icons.broken_image_outlined).evaluate()).isEmpty();
      }

      check(transport.downloads).equals(1);
      check(store.isDeletedOnAccount(address)).isTrue();
    });

    testWidgets('a provider for one address equals another for the same one', (
      tester,
    ) async {
      const address = 'e';
      check(
        BlobImage(address, blobService: () => service),
      ).equals(BlobImage(address, blobService: () => null));
      check(
        BlobImage(address, blobService: () => service).hashCode,
      ).equals(BlobImage(address, blobService: () => null).hashCode);
    });
  });
}

/// A transport with nothing behind it: every blob this test draws was
/// attached on this device, so nothing is ever downloaded.
class _ReachesNoServer implements BlobTransport {
  @override
  Future<BlobDownload> download(String ciphertextHash) async =>
      throw StateError('this test reaches no server');

  @override
  Future<void> upload(String ciphertextHash, List<int> bytes) async =>
      throw StateError('this test reaches no server');

  @override
  Future<void> delete(String ciphertextHash) async =>
      throw StateError('this test reaches no server');
}

/// An account that has deleted every blob it is asked for.
class _AnswersDeleted implements BlobTransport {
  int downloads = 0;

  @override
  Future<BlobDownload> download(String ciphertextHash) async {
    downloads++;
    return const BlobDeletedOnAccount();
  }

  @override
  Future<void> upload(String ciphertextHash, List<int> bytes) async =>
      throw StateError('this test uploads nothing');

  @override
  Future<void> delete(String ciphertextHash) async =>
      throw StateError('this test deletes nothing');
}

/// A one-pixel PNG, so a decode is a real decode of real bytes.
const _onePixelPng = <int>[
  0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, //
  0x00, 0x00, 0x00, 0x0d, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1f, 0x15, 0xc4,
  0x89, 0x00, 0x00, 0x00, 0x0a, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9c, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0d, 0x0a, 0x2d, 0xb4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4e, 0x44, 0xae,
  0x42, 0x60, 0x82,
];
