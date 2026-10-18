import 'dart:typed_data';

import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/app_theme.dart';
import 'package:keepclone/core/core_bindings.dart' as core;
import 'package:keepclone/notes/colour/note_palette.dart';
import 'package:keepclone/notes/list/layout/note_card_metrics.dart';
import 'package:keepclone/notes/list/widgets/note_card.dart';
import 'package:keepclone/notes/pictures/attachment_tile.dart';
import 'package:keepclone/notes/pictures/picture_arrivals.dart';
import 'package:keepclone/notes/pictures/picture_source.dart';

import '../pictures/picture_fixture.dart';

/// A card draws its collage as Keep does: flush with the card's top and
/// side edges, clipped to its rounded corners, and the text below it at
/// the card's own padding. A card without pictures is untouched by it.
///
/// A tile not drawn yet and the play mark below it both stand on the
/// note's colour, so on a coloured card both wear its control step, and
/// on Default the scheme's grey pair.
void main() {
  testWidgets('a card with pictures draws the collage from edge to edge '
      'at its top', (tester) async {
    await _pump(tester, _card(pictures: 3));

    final surface = _surface(tester);
    final tiles = find.byType(AttachmentTile);
    final first = tester.getRect(tiles.first);
    final last = tester.getRect(tiles.last);

    check(first.top).equals(surface.top);
    check(first.left).equals(surface.left);
    check(last.right).equals(surface.right);
  });

  testWidgets('the collage is clipped to the card\'s rounded corners', (
    tester,
  ) async {
    await _pump(tester, _card(pictures: 1, colour: _coral));

    final surface = _surface(tester);
    final pixels = await _pixelsOf(tester);
    final ground = pixels.at(surface.topLeft - const Offset(2, 2));
    final picture = _pictureColour(tester);
    final topRight = surface.topRight - const Offset(2, 0);

    check(pixels.at(surface.topLeft + const Offset(1, 1))).equals(ground);
    check(pixels.at(topRight + const Offset(0, 1))).equals(ground);
    check(pixels.at(surface.topLeft + const Offset(1, 20))).equals(picture);
    check(pixels.at(topRight + const Offset(0, 20))).equals(picture);
  });

  testWidgets('the title sits the card\'s padding below the collage and '
      'in from its sides', (tester) async {
    await _pump(tester, _card(pictures: 3));

    final surface = _surface(tester);
    final collage = tester.getRect(find.byType(ReservedAttachmentBoxes));
    final title = tester.getRect(find.text(_title));
    final titleWidth = _paragraphOf(tester).constraints.maxWidth;

    check(title.top).equals(collage.bottom + 12);
    check(title.left).equals(surface.left + 12);
    check(titleWidth).equals(surface.width - 24);
  });

  testWidgets('a card without pictures keeps its title at the card\'s '
      'padding', (tester) async {
    await _pump(tester, _card(pictures: 0));

    final surface = _surface(tester);
    final title = tester.getRect(find.text(_title));

    check(title.top).equals(surface.top + 12);
    check(title.left).equals(surface.left + 12);
    check(_paragraphOf(tester).constraints.maxWidth).equals(surface.width - 24);
  });

  testWidgets('a card of four, five, six, seven and sixty pictures draws '
      'four, five, six, six and six', (tester) async {
    final drawn = <int>[];
    for (final count in [4, 5, 6, 7, 60]) {
      await _pump(tester, _card(pictures: count));
      drawn.add(find.byType(AttachmentTile).evaluate().length);
    }

    check(drawn).deepEquals([4, 5, 6, 6, 6]);
  });

  testWidgets('a card of seven draws the newest six, newest first, in two '
      'full rows', (tester) async {
    await _pump(tester, _card(pictures: 7));

    check(_drawnRows(tester)).deepEquals([
      [_hashOf(7), _hashOf(6), _hashOf(5)],
      [_hashOf(4), _hashOf(3), _hashOf(2)],
    ]);
  });

  testWidgets('a card of five keeps its short row at the top', (tester) async {
    await _pump(tester, _card(pictures: 5));

    check(_drawnRows(tester)).deepEquals([
      [_hashOf(5), _hashOf(4)],
      [_hashOf(3), _hashOf(2), _hashOf(1)],
    ]);
  });

  group('a picture not drawn yet stands on the card', () {
    for (final brightness in Brightness.values) {
      testWidgets('on a coloured card in ${brightness.name}, a waiting and '
          'a broken tile wear the control step', (tester) async {
        await _pump(
          tester,
          _card(pictures: 2, colour: _coral),
          brightness: brightness,
          pictures: _secondBroken(),
        );

        final scheme = _scheme(tester);
        final control = NotePalette.controlSurfaceOf(
          NotePalette.surfaceOf(_coral, scheme)!,
          scheme,
        );
        check(_tileFills(tester)).deepEquals([control, control]);
        check(_glyphColour(tester)).equals(scheme.onSurface);
      });

      testWidgets('on a Default card in ${brightness.name}, they keep the '
          "scheme's grey pair", (tester) async {
        await _pump(
          tester,
          _card(pictures: 2),
          brightness: brightness,
          pictures: _secondBroken(),
        );

        final scheme = _scheme(tester);
        final grey = scheme.surfaceContainerHighest;
        check(_tileFills(tester)).deepEquals([grey, grey]);
        check(_glyphColour(tester)).equals(scheme.onSurfaceVariant);
      });
    }
  });

  group('the play mark stands on the card', () {
    for (final brightness in Brightness.values) {
      testWidgets('on a coloured card in ${brightness.name}, it wears the '
          'control step with an onSurface glyph', (tester) async {
        await _pump(
          tester,
          _card(pictures: 0, colour: _coral, plays: true),
          brightness: brightness,
        );

        final scheme = _scheme(tester);
        final control = NotePalette.controlSurfaceOf(
          NotePalette.surfaceOf(_coral, scheme)!,
          scheme,
        );
        check(
          _playMark(tester),
        ).equals((circle: control, glyph: scheme.onSurface));
      });

      testWidgets('on a Default card in ${brightness.name}, it keeps the '
          "scheme's grey pair", (tester) async {
        await _pump(
          tester,
          _card(pictures: 0, plays: true),
          brightness: brightness,
        );

        final scheme = _scheme(tester);
        check(_playMark(tester)).equals((
          circle: scheme.surfaceContainerHighest,
          glyph: scheme.onSurfaceVariant,
        ));
      });

      testWidgets('on a coloured card in ${brightness.name}, it wears what '
          'a picture not drawn yet beside it wears', (tester) async {
        await _pump(
          tester,
          _card(pictures: 1, colour: _coral, plays: true),
          brightness: brightness,
        );

        check(_tileFills(tester)).deepEquals([_playMark(tester).circle]);
      });
    }
  });
}

/// The play mark's circle and the colour of the glyph on it.
({Color circle, Color? glyph}) _playMark(WidgetTester tester) {
  final glyph = find.byIcon(Icons.play_arrow);
  final circle = tester.widget<DecoratedBox>(
    find.ancestor(of: glyph, matching: find.byType(DecoratedBox)).first,
  );
  return (
    circle: (circle.decoration as BoxDecoration).color!,
    glyph: tester.widget<Icon>(glyph).color,
  );
}

/// A core holding none of the card's pictures, whose second picture's
/// bytes are not the ones it names: one tile waits, one is broken.
PictureCore _secondBroken() {
  final hash = _hashOf(2);
  return PictureCore()
    ..refusals[hash] = core.Failure.blobAddressMismatch(
      expected: hash,
      actual: 'other',
    );
}

/// The pictures the card draws, as rows read off the screen: the tiles
/// grouped by where their tops are, top row first, left to right.
List<List<String>> _drawnRows(WidgetTester tester) {
  final tiles = [
    for (final element in find.byType(AttachmentTile).evaluate())
      (
        rect: tester.getRect(find.byWidget(element.widget)),
        hash: (element.widget as AttachmentTile).attachment.hash,
      ),
  ];
  final tops = {for (final tile in tiles) tile.rect.top}.toList()..sort();
  return [
    for (final top in tops)
      _leftToRight([
        for (final tile in tiles)
          if (tile.rect.top == top) tile,
      ]),
  ];
}

List<String> _leftToRight(List<({Rect rect, String hash})> row) {
  final ordered = [...row]
    ..sort((one, other) => one.rect.left.compareTo(other.rect.left));
  return [for (final tile in ordered) tile.hash];
}

ColorScheme _scheme(WidgetTester tester) =>
    Theme.of(tester.element(find.byType(NoteCard))).colorScheme;

/// The flat box each tile draws while it has no picture, in the
/// collage's order.
List<Color> _tileFills(WidgetTester tester) => [
  for (final tile in find.byType(AttachmentTile).evaluate())
    tester
        .widget<ColoredBox>(
          find.descendant(
            of: find.byWidget(tile.widget),
            matching: find.byType(ColoredBox),
          ),
        )
        .color,
];

Color? _glyphColour(WidgetTester tester) =>
    tester.widget<Icon>(find.byIcon(Icons.broken_image_outlined)).color;

const _title = 'Holiday';

const _columnWidth = 180.0;

final _coral = NotePalette.swatches.first.value;

final _boundary = GlobalKey();

/// The card's own surface: the [Card]'s box less the margin round it.
Rect _surface(WidgetTester tester) =>
    NoteCardGeometry.margin.deflateRect(tester.getRect(find.byType(Card)));

RenderParagraph _paragraphOf(WidgetTester tester) =>
    tester.renderObject<RenderParagraph>(find.text(_title));

/// The fill a tile on a coral card draws while its bytes are elsewhere,
/// which is every tile here, as the screen's eight bits a channel
/// hold it: the blend is worked out in fractions of a channel.
Color _pictureColour(WidgetTester tester) {
  final scheme = _scheme(tester);
  final fill = NotePalette.surfaceOf(_coral, scheme)!;
  return Color(NotePalette.controlSurfaceOf(fill, scheme).toARGB32());
}

/// Pumps [card] alone, or under a picture source over [pictures] when
/// one is given; without one, every tile waits.
Future<void> _pump(
  WidgetTester tester,
  core.Card card, {
  Brightness brightness = Brightness.light,
  PictureCore? pictures,
}) async {
  tester.view.physicalSize = const Size(400, 600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  addTearDown(imageCache.clear);
  final underSource = _sourceOver(pictures);
  await tester.pumpWidget(
    MaterialApp(
      theme: brightness == Brightness.light ? AppTheme.light : AppTheme.dark,
      home: Scaffold(
        body: Builder(
          builder: (context) {
            final metrics = NoteCardMetrics.of(
              context,
              columnWidth: _columnWidth,
            );
            final drawn = NoteCard(
              card: card,
              preview: metrics.planFor(card),
              attachments: metrics.attachmentsFor(card),
              onTap: () {},
            );
            return RepaintBoundary(
              key: _boundary,
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(width: _columnWidth, child: underSource(drawn)),
              ),
            );
          },
        ),
      ),
    ),
  );
  await tester.pump();
}

/// Mounts what a card is drawn in under a picture source over
/// [pictures], or leaves it alone when there is none.
Widget Function(Widget) _sourceOver(PictureCore? pictures) {
  if (pictures == null) return (child) => child;
  final arrivals = PictureArrivals(pictures.client);
  addTearDown(arrivals.dispose);
  return (child) => PictureSource(
    core: pictures.client,
    arrivals: arrivals,
    presence: null,
    child: child,
  );
}

String _hashOf(int number) => '$number'.padLeft(64, 'a');

Future<_Pixels> _pixelsOf(WidgetTester tester) async {
  final boundary =
      _boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final pixels = await tester.runAsync(() async {
    final image = await boundary.toImage();
    final bytes = await image.toByteData();
    final width = image.width;
    image.dispose();
    return _Pixels(bytes!, width);
  });
  return pixels!;
}

/// The boundary's pixels at one logical pixel each, which is what the
/// view's ratio of one makes them.
class _Pixels {
  _Pixels(this.bytes, this.width);

  final ByteData bytes;
  final int width;

  Color at(Offset offset) {
    final index = (offset.dy.toInt() * width + offset.dx.toInt()) * 4;
    return Color.fromARGB(
      bytes.getUint8(index + 3),
      bytes.getUint8(index),
      bytes.getUint8(index + 1),
      bytes.getUint8(index + 2),
    );
  }
}

/// A card of [pictures] pictures, and a voice memo after them when it
/// [plays].
core.Card _card({required int pictures, String? colour, bool plays = false}) =>
    core.Card(
      id: 'note-1',
      title: _title,
      preview: const core.CardPreview(
        lines: [],
        tickedCount: 0,
        truncated: false,
      ),
      pinned: false,
      archived: false,
      colour: colour,
      labels: const [],
      showsCheckboxes: false,
      attachments: [
        for (var number = 1; number <= pictures; number++)
          core.CardAttachment(
            hash: _hashOf(number),
            mime: 'image/jpeg',
            isImage: true,
            width: 1000,
            height: 750,
            delivery: core.Delivery.delivered,
          ),
        if (plays)
          const core.CardAttachment(
            hash: 'memo',
            mime: 'audio/mp4',
            isImage: false,
            delivery: core.Delivery.delivered,
          ),
      ],
    );
