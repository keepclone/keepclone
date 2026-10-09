import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/notes/pictures/attachment_tile.dart';

import 'picture_fixture.dart';

const _box = Size(160, 120);

Widget _tile(CardAttachment attachment, {Size size = _box, Color? surface}) =>
    AttachmentTile(attachment: attachment, size: size, surface: surface);

/// A core that answers [hash] with bytes that are not the ones named.
PictureCore _mismatching(String hash) => PictureCore()
  ..refusals[hash] = Failure.blobAddressMismatch(
    expected: hash,
    actual: 'other',
  );

ColorScheme _scheme(WidgetTester tester) =>
    Theme.of(tester.element(find.byType(AttachmentTile))).colorScheme;

/// The one flat box the tile draws while it has no picture to show.
Color _fillOf(WidgetTester tester) => tester
    .widget<ColoredBox>(
      find.descendant(
        of: find.byType(AttachmentTile),
        matching: find.byType(ColoredBox),
      ),
    )
    .color;

Color? _glyphColour(WidgetTester tester) =>
    tester.widget<Icon>(find.byIcon(Icons.broken_image_outlined)).color;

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

  group('what a waiting or broken tile wears', () {
    const note = Color(0xFF256377);
    const handed = Color(0xFF3A7486);

    testWidgets('a tile handed a surface waits on it', (tester) async {
      await pumpUnderSource(
        tester,
        PictureCore(),
        _tile(picture('w1'), surface: handed),
      );

      check(_fillOf(tester)).equals(handed);
    });

    // The decoder runs off the test's fake clock, so without runAsync
    // the bytes are held and never decoded: the wait a person sees most.
    testWidgets('a tile handed a surface waits on it while its bytes '
        'decode', (tester) async {
      final core = PictureCore()..bytes['w7'] = threeByTwoPng;

      await pumpUnderSource(
        tester,
        core,
        _tile(picture('w7'), surface: handed),
      );

      check(core.asked('w7')).equals(1);
      expect(find.byType(RawImage), findsNothing);
      check(_fillOf(tester)).equals(handed);
    });

    testWidgets('a tile handed a surface waits on it with nothing to '
        'reach', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Center(child: _tile(picture('w2'), surface: handed)),
        ),
      );

      check(_fillOf(tester)).equals(handed);
    });

    testWidgets('a broken tile handed a surface draws on it, with the glyph '
        'in onSurface', (tester) async {
      await pumpUnderSource(
        tester,
        _mismatching('w3'),
        _tile(picture('w3'), surface: handed),
      );

      check(_fillOf(tester)).equals(handed);
      check(_glyphColour(tester)).equals(_scheme(tester).onSurface);
    });

    testWidgets("a tile handed none waits on the scheme's highest "
        'container', (tester) async {
      await pumpUnderSource(tester, PictureCore(), _tile(picture('w4')));

      check(_fillOf(tester)).equals(_scheme(tester).surfaceContainerHighest);
    });

    testWidgets("a broken tile handed none keeps the scheme's grey pair", (
      tester,
    ) async {
      await pumpUnderSource(tester, _mismatching('w5'), _tile(picture('w5')));

      final scheme = _scheme(tester);
      check(_fillOf(tester)).equals(scheme.surfaceContainerHighest);
      check(_glyphColour(tester)).equals(scheme.onSurfaceVariant);
    });

    testWidgets('the surface is paint: the box does not move', (tester) async {
      await pumpUnderSource(
        tester,
        _mismatching('w6'),
        _tile(picture('w6'), surface: note),
      );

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

  group('a picture whose download failed, in the note', () {
    const retryLabel = 'Image did not download, try again';

    /// A tile in the note, the one with a tap of its own, under a
    /// presence whose status names [hash] as stalled.
    Future<(PictureCore, List<String>)> pumpStalled(
      WidgetTester tester,
      String hash, {
      bool inTheNote = true,
      List<String>? stalled,
    }) async {
      final core = PictureCore()..stalled = stalled ?? [hash];
      final presence = await core.presence();
      addTearDown(presence.dispose);
      final opened = <String>[];
      await pumpUnderSource(
        tester,
        core,
        AttachmentTile(
          attachment: picture(hash),
          size: _box,
          onTap: inTheNote ? () => opened.add(hash) : null,
        ),
        presence: presence,
      );
      return (core, opened);
    }

    testWidgets('wears the retry glyph, and is named as a button that '
        'tries again', (tester) async {
      final semantics = tester.ensureSemantics();

      await pumpStalled(tester, 'r1');

      expect(find.byIcon(Icons.refresh), findsOneWidget);
      expect(
        tester.getSemantics(find.bySemanticsLabel(retryLabel)),
        containsSemantics(label: retryLabel, isButton: true),
      );
      check(tester.getSize(find.byType(AttachmentTile))).equals(_box);
      semantics.dispose();
    });

    testWidgets('on a card the box stays plain and takes no tap', (
      tester,
    ) async {
      await pumpStalled(tester, 'r2', inTheNote: false);

      expect(find.byIcon(Icons.refresh), findsNothing);
      expect(find.bySemanticsLabel(retryLabel), findsNothing);
    });

    testWidgets('a picture merely on its way wears nothing and opens the '
        'viewer', (tester) async {
      final (core, opened) = await pumpStalled(tester, 'r3', stalled: []);

      await tester.tap(find.byType(AttachmentTile));
      await tester.pump();

      expect(find.byIcon(Icons.refresh), findsNothing);
      check(opened).deepEquals(['r3']);
      check(core.tried('r3')).equals(0);
    });

    testWidgets('a tap tries that picture again and loads it again, and '
        'opens no viewer', (tester) async {
      final (core, opened) = await pumpStalled(tester, 'r4');
      check(core.asked('r4')).equals(1);

      await tester.tap(find.byType(AttachmentTile));
      await tester.pump();
      await tester.pump();

      check(core.tried('r4')).equals(1);
      check(core.asked('r4')).equals(2);
      check(opened).isEmpty();
    });

    // The decoder runs off the test's fake clock, so the bytes the try
    // brought are held there: the load is still out.
    testWidgets('while the try is out the tile is the plain box', (
      tester,
    ) async {
      final (core, _) = await pumpStalled(tester, 'r5');
      core.bytes['r5'] = threeByTwoPng;

      await tester.tap(find.byType(AttachmentTile));
      await tester.pump();
      await tester.pump();

      check(core.asked('r5')).equals(2);
      expect(find.byIcon(Icons.refresh), findsNothing);
      expect(find.byType(RawImage), findsNothing);
    });

    testWidgets('a try that fails again wears the glyph again', (
      tester,
    ) async {
      final (core, _) = await pumpStalled(tester, 'r6');

      await tester.tap(find.byType(AttachmentTile));
      await tester.pump();
      await tester.pump();
      await tester.pump();

      check(core.asked('r6')).equals(2);
      expect(find.byIcon(Icons.refresh), findsOneWidget);
    });

    testWidgets('a try the core refuses leaves the glyph and loads '
        'nothing', (tester) async {
      final (core, _) = await pumpStalled(tester, 'r7');
      core.tryRefusal = const Failure.offline();

      await tester.tap(find.byType(AttachmentTile));
      await tester.pump();
      await tester.pump();

      check(core.tried('r7')).equals(1);
      check(core.asked('r7')).equals(1);
      expect(find.byIcon(Icons.refresh), findsOneWidget);
    });
  });

  testWidgets('a tile that already drew its picture does not load it '
      'again when its bytes arrive again', (tester) async {
    final core = PictureCore()..bytes['d1'] = threeByTwoPng;
    await tester.runAsync(
      () => pumpUnderSource(tester, core, _tile(picture('d1'))),
    );
    await _untilDrawn(tester);
    check(core.asked('d1')).equals(1);

    core.client.raise(const CoreEvent.attachmentsArrived(hashes: ['d1']));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    await tester.pump();

    check(core.asked('d1')).equals(1);
    expect(find.byType(RawImage), findsOneWidget);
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
