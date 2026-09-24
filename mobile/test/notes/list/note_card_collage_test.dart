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

/// A card draws its collage as Keep does: flush with the card's top and
/// side edges, clipped to its rounded corners, and the text below it at
/// the card's own padding. A card without pictures is untouched by it.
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
}

const _title = 'Holiday';

const _columnWidth = 180.0;

final _coral = NotePalette.swatches.first.value;

final _boundary = GlobalKey();

/// The card's own surface: the [Card]'s box less the margin round it.
Rect _surface(WidgetTester tester) =>
    NoteCardGeometry.margin.deflateRect(tester.getRect(find.byType(Card)));

RenderParagraph _paragraphOf(WidgetTester tester) =>
    tester.renderObject<RenderParagraph>(find.text(_title));

/// The fill a tile draws while its bytes are elsewhere, which is every
/// tile here: no picture source is mounted.
Color _pictureColour(WidgetTester tester) => Theme.of(
  tester.element(find.byType(NoteCard)),
).colorScheme.surfaceContainerHighest;

Future<void> _pump(WidgetTester tester, core.Card card) async {
  tester.view.physicalSize = const Size(400, 600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light,
      home: Scaffold(
        body: Builder(
          builder: (context) {
            final metrics = NoteCardMetrics.of(
              context,
              columnWidth: _columnWidth,
            );
            return RepaintBoundary(
              key: _boundary,
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: _columnWidth,
                  child: NoteCard(
                    card: card,
                    preview: metrics.planFor(card),
                    attachments: metrics.attachmentsFor(card),
                    onTap: () {},
                  ),
                ),
              ),
            );
          },
        ),
      ),
    ),
  );
}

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

core.Card _card({required int pictures, String? colour}) => core.Card(
  id: 'note-1',
  title: _title,
  preview: const core.CardPreview(lines: [], tickedCount: 0, truncated: false),
  pinned: false,
  archived: false,
  colour: colour,
  labels: const [],
  showsCheckboxes: false,
  attachments: [
    for (var number = 1; number <= pictures; number++)
      core.CardAttachment(
        hash: '$number'.padLeft(64, 'a'),
        mime: 'image/jpeg',
        isImage: true,
        width: 1000,
        height: 750,
        delivery: core.Delivery.delivered,
      ),
  ],
);
