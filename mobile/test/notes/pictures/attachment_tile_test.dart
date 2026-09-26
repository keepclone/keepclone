import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/notes/pictures/attachment_tile.dart';

import 'picture_fixture.dart';

const _box = Size(160, 120);

Widget _tile(CardAttachment attachment, {Size size = _box}) =>
    AttachmentTile(attachment: attachment, size: size);

void main() {
  group('the mark says what the account holds', () {
    testWidgets('a delivered picture wears no mark', (tester) async {
      await pumpUnderSource(tester, PictureCore(), _tile(picture('t1')));

      expect(find.bySemanticsLabel(RegExp('upload')), findsNothing);
    });

    testWidgets('an owed picture says it is not uploaded yet', (tester) async {
      await pumpUnderSource(
        tester,
        PictureCore(),
        _tile(picture('t2', delivery: Delivery.owed)),
      );

      expect(find.bySemanticsLabel('Not uploaded yet'), findsOneWidget);
    });

    testWidgets('an owed picture on a full account says it waits for space', (
      tester,
    ) async {
      final core = PictureCore(accountState: AccountState.full);
      final presence = await core.presence();

      await pumpUnderSource(
        tester,
        core,
        _tile(picture('t3', delivery: Delivery.owed)),
        presence: presence,
      );

      expect(
        find.bySemanticsLabel('Not uploaded yet, waiting for space'),
        findsOneWidget,
      );
    });

    testWidgets('an owed picture moves to waiting when the account fills', (
      tester,
    ) async {
      final core = PictureCore();
      final presence = await core.presence();
      await pumpUnderSource(
        tester,
        core,
        _tile(picture('t4', delivery: Delivery.owed)),
        presence: presence,
      );

      core.accountState = AccountState.full;
      await presence.readStatus();
      await tester.pump();

      expect(
        find.bySemanticsLabel('Not uploaded yet, waiting for space'),
        findsOneWidget,
      );
    });

    testWidgets('a picture refused as too large says so', (tester) async {
      await pumpUnderSource(
        tester,
        PictureCore(),
        _tile(picture('t5', delivery: Delivery.tooLarge)),
      );

      expect(find.bySemanticsLabel('Too large to upload'), findsOneWidget);
    });

    testWidgets('too large wins over a full account', (tester) async {
      final core = PictureCore(accountState: AccountState.full);
      final presence = await core.presence();

      await pumpUnderSource(
        tester,
        core,
        _tile(picture('t6', delivery: Delivery.tooLarge)),
        presence: presence,
      );

      expect(find.bySemanticsLabel('Too large to upload'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('waiting')), findsNothing);
    });

    testWidgets('a tile too small to hold the mark wears none', (tester) async {
      await pumpUnderSource(
        tester,
        PictureCore(),
        _tile(
          picture('t7', delivery: Delivery.owed),
          size: const Size(200, 20),
        ),
      );

      expect(find.bySemanticsLabel('Not uploaded yet'), findsNothing);
    });
  });

  group('what a tile draws while the picture is not drawable', () {
    testWidgets('bytes the account does not hold yet keep the box flat', (
      tester,
    ) async {
      final core = PictureCore();

      await pumpUnderSource(tester, core, _tile(picture('t8')));

      check(core.asked('t8')).equals(1);
      expect(find.byType(Image), findsOneWidget);
      expect(find.byIcon(Icons.broken_image_outlined), findsNothing);
      check(tester.getSize(find.byType(AttachmentTile))).equals(_box);
    });

    // The core leaves such a picture out of the list; this is the moment
    // between the load's answer and the list that no longer names it.
    testWidgets('a picture deleted on the account keeps the box flat, with '
        'no glyph', (tester) async {
      final core = PictureCore()
        ..refusals['t9'] = const Failure.blobDeleted(hash: 't9');

      await pumpUnderSource(tester, core, _tile(picture('t9')));

      expect(find.byIcon(Icons.broken_image_outlined), findsNothing);
      expect(
        find.bySemanticsLabel('This image cannot be displayed'),
        findsNothing,
      );
      check(tester.getSize(find.byType(AttachmentTile))).equals(_box);
    });

    testWidgets('bytes that are not the ones named draw the broken glyph', (
      tester,
    ) async {
      final core = PictureCore()
        ..refusals['t10'] = const Failure.blobAddressMismatch(
          expected: 't10',
          actual: 'other',
        );

      await pumpUnderSource(tester, core, _tile(picture('t10')));

      expect(
        find.bySemanticsLabel('This image cannot be displayed'),
        findsOneWidget,
      );
    });

    testWidgets('a tile with nothing to reach asks for no bytes', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(home: Center(child: _tile(picture('t11')))),
      );

      expect(find.byType(Image), findsNothing);
      check(tester.getSize(find.byType(AttachmentTile))).equals(_box);
    });
  });

  testWidgets('bytes that arrive are drawn in the same box', (tester) async {
    final core = PictureCore()..bytes['t12'] = threeByTwoPng;

    await tester.runAsync(
      () => pumpUnderSource(tester, core, _tile(picture('t12'))),
    );
    await _untilDrawn(tester);

    final image = tester.widget<Image>(find.byType(Image));
    check(image.fit).equals(BoxFit.cover);
    expect(find.byType(RawImage), findsOneWidget);
    check(tester.getSize(find.byType(AttachmentTile))).equals(_box);
  });

  testWidgets('an arrival makes the tiles it names ask again, and only '
      'them', (tester) async {
    final core = PictureCore();
    await pumpUnderSource(
      tester,
      core,
      Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _tile(picture('a1')),
          _tile(picture('a2')),
          _tile(picture('a3')),
        ],
      ),
    );
    check([
      core.asked('a1'),
      core.asked('a2'),
      core.asked('a3'),
    ]).deepEquals([1, 1, 1]);

    core.client.raise(const CoreEvent.attachmentsArrived(hashes: ['a1', 'a3']));
    await tester.pump();
    await tester.pump();

    check([
      core.asked('a1'),
      core.asked('a2'),
      core.asked('a3'),
    ]).deepEquals([2, 1, 2]);
  });

  testWidgets('a tile decodes its picture at the size of its box, not the '
      "picture's", (tester) async {
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final core = PictureCore()..bytes['t20'] = threeByTwoPng;

    await pumpUnderSource(
      tester,
      core,
      const AttachmentTile(attachment: _huge, size: Size(120, 90)),
    );

    final drawn = tester.widget<Image>(
      find.descendant(
        of: find.byType(AttachmentTile),
        matching: find.byType(Image),
      ),
    );
    check(drawn.image).isA<ResizeImage>()
      ..has((image) => image.width, 'width').equals(360)
      ..has((image) => image.height, 'height').isNull();
  });
}

/// The decoder runs off the test's fake clock: real time is given to it
/// until the frame is on screen.
Future<void> _untilDrawn(WidgetTester tester) async {
  for (var attempt = 0; attempt < 20; attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
    if (find.byType(RawImage).evaluate().isNotEmpty) return;
  }
}

/// A picture as a camera takes it, far wider than any box it is drawn in.
const _huge = CardAttachment(
  hash: 't20',
  mime: 'image/jpeg',
  isImage: true,
  width: 2560,
  height: 1920,
  delivery: Delivery.delivered,
);
