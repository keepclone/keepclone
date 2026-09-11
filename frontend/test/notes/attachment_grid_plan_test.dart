import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/domain/note_attachment.dart';
import 'package:keepclone/notes/presentation/attachments/attachment_grid_plan.dart';

/// The width a narrow card's content lays out across, which is what the two
/// surfaces are compared at.
const _width = 130.0;

const _gap = AttachmentGridGeometry.gap;

/// The bound a card draws under. The editor passes null and draws every row.
const _cardRows = 2;

/// One image, named so a row can be read back as the order it was added in.
NoteAttachment _image(int number, {int width = 100, int height = 100}) =>
    NoteAttachment(
      ciphertextHash: '$number'.padLeft(64, '0'),
      mime: 'image/png',
      width: width,
      height: height,
    );

/// The numbers the tiles were built from, row by row, so a claim about the
/// order reads as the order.
List<List<int>> _order(AttachmentGridPlan plan) => [
  for (final row in plan.rows)
    [
      for (final tile in row.tiles)
        int.parse(tile.attachment.ciphertextHash.substring(56)),
    ],
];

List<NoteAttachment> _images(int count) => [
  for (var number = 1; number <= count; number++) _image(number),
];

AttachmentGridPlan _onACard(List<NoteAttachment> attachments) =>
    AttachmentGridPlan.measure(attachments, width: _width, maxRows: _cardRows);

AttachmentGridPlan _inTheEditor(List<NoteAttachment> attachments) =>
    AttachmentGridPlan.measure(attachments, width: _width);

void main() {
  group('the order', () {
    test('four images added in order draw as [[4], [3, 2, 1]]', () {
      check(_order(_inTheEditor(_images(4)))).deepEquals([
        [4],
        [3, 2, 1],
      ]);
    });

    test('one image is one row of one', () {
      check(_order(_inTheEditor(_images(1)))).deepEquals([
        [1],
      ]);
    });

    test('three fill a row and push nothing above it', () {
      check(_order(_inTheEditor(_images(3)))).deepEquals([
        [3, 2, 1],
      ]);
    });

    test('seven draw as three rows, newest on top', () {
      check(_order(_inTheEditor(_images(7)))).deepEquals([
        [7],
        [6, 5, 4],
        [3, 2, 1],
      ]);
    });

    test('the record order itself is never rearranged', () {
      // The reversal is the collage's and belongs nowhere else: a query that
      // sorted for it would rearrange somebody's photographs.
      final attachments = _images(4);
      _inTheEditor(attachments);

      check(
        attachments.map((each) => each.ciphertextHash),
      ).deepEquals(_images(4).map((each) => each.ciphertextHash));
    });
  });

  group('what each surface draws', () {
    test('six images all fit on a card', () {
      check(_order(_onACard(_images(6)))).deepEquals([
        [6, 5, 4],
        [3, 2, 1],
      ]);
    });

    test('and a seventh shows the four newest, saying nothing about the '
        'rest', () {
      check(_order(_onACard(_images(7)))).deepEquals([
        [7],
        [6, 5, 4],
      ]);
    });

    test('while the editor draws every row of the same note', () {
      check(_inTheEditor(_images(7)).rows.length).equals(3);
    });

    test('and neither bounds a row: the rows a card shares with the editor '
        'are exactly as tall', () {
      final card = _onACard(_images(7));
      final editor = _inTheEditor(_images(7));

      check(
        card.rows.map((row) => row.height),
      ).deepEquals(editor.rows.take(_cardRows).map((row) => row.height));
    });
  });

  group('a row is fitted to the width it was given', () {
    test('one square image spans the width at that width', () {
      final row = _inTheEditor([_image(1)]).rows.single;

      check(row.tiles.single.size.width).equals(_width);
      check(row.height).equals(_width);
    });

    test('a tall screenshot makes a row taller than it is wide', () {
      final row = _inTheEditor([
        _image(1, width: 1080, height: 2400),
      ]).rows.single;

      check(row.height).isGreaterThan(_width);
      check(row.tiles.single.size.width).equals(_width);
    });

    test('three panoramas make a hairline', () {
      final row = _inTheEditor([
        for (var number = 1; number <= 3; number++)
          _image(number, width: 4000, height: 400),
      ]).rows.single;

      check(row.height).isLessThan(_width / 10);
    });

    test('every tile in a row shares the row height', () {
      final row = _inTheEditor([
        _image(1, width: 100, height: 100),
        _image(2, width: 300, height: 100),
        _image(3, width: 100, height: 300),
      ]).rows.single;

      for (final tile in row.tiles) {
        check(tile.size.height).equals(row.height);
      }
    });

    test('the tiles and the gaps sum to exactly the width, whatever the '
        'aspects', () {
      // A row that summed past its width overflows by a fraction of a pixel,
      // which draws as a stripe and reads as nothing at all.
      for (final aspects in [
        [(1, 1)],
        [(16, 9), (3, 4)],
        [(1080, 2400), (4000, 400), (7, 5)],
        [(1, 3), (1, 3), (1, 3)],
      ]) {
        final row = _inTheEditor([
          for (final (index, (width, height)) in aspects.indexed)
            _image(index + 1, width: width, height: height),
        ]).rows.single;

        var laidOut = 0.0;
        for (var index = 0; index < row.tiles.length; index++) {
          if (index > 0) laidOut += _gap;
          laidOut += row.tiles[index].size.width;
        }

        check(laidOut).equals(_width);
      }
    });

    test('a tile keeps its own aspect, so nothing is cropped by the '
        'packing', () {
      // The row draws them newest first, so the wide one added first is the
      // one on the right.
      final row = _inTheEditor([
        _image(1, width: 300, height: 100),
        _image(2, width: 100, height: 300),
      ]).rows.single;

      check(
        row.tiles.first.size.width / row.tiles.first.size.height,
      ).isCloseTo(1 / 3, 0.001);
      check(
        row.tiles.last.size.width / row.tiles.last.size.height,
      ).isCloseTo(3, 0.001);
    });
  });

  group('the height the card reserves', () {
    test('is the rows it draws, stacked with a gap between them', () {
      final plan = _inTheEditor(_images(4));

      var stacked = 0.0;
      for (var index = 0; index < plan.rows.length; index++) {
        if (index > 0) stacked += _gap;
        stacked += plan.rows[index].height;
      }
      check(plan.height).equals(stacked);
    });

    test('and is zero for a note that holds nothing', () {
      check(
        AttachmentGridPlan.measure(const [], width: _width).height,
      ).equals(0);
    });

    test('a card is bounded at two rows and is therefore shorter than the '
        'editor for the same note', () {
      check(
        _onACard(_images(7)).height,
      ).isLessThan(_inTheEditor(_images(7)).height);
    });
  });

  group('what the collage does not draw', () {
    test('a voice memo is no tile, and the note says it holds one', () {
      final plan = _inTheEditor([
        const NoteAttachment(ciphertextHash: 'a', mime: 'audio/mp4'),
      ]);

      check(plan.rows).isEmpty();
      check(plan.height).equals(0);
      check(plan.holdsSomethingToPlay).isTrue();
    });

    test('and it does not take a place in the row beside the pictures', () {
      final plan = _inTheEditor([
        _image(1),
        const NoteAttachment(ciphertextHash: 'a', mime: 'audio/mp4'),
        _image(2),
      ]);

      check(_order(plan)).deepEquals([
        [2, 1],
      ]);
      check(plan.holdsSomethingToPlay).isTrue();
    });

    test('a note of pictures alone has nothing to play', () {
      check(_inTheEditor(_images(2)).holdsSomethingToPlay).isFalse();
    });

    test('an image whose declared box has no shape is drawn nowhere, and is '
        'not a thing to play either', () {
      // A record another device wrote: `NoteAttachment` requires both
      // dimensions on an image and not that they are positive, and a zero
      // divides the row into NaN rather than into a wrong number.
      final plan = _inTheEditor([_image(1, width: 100, height: 0)]);

      check(plan.rows).isEmpty();
      check(plan.holdsSomethingToPlay).isFalse();
    });
  });

  group('the viewer reads the order off the plan', () {
    test('which is the order the collage drew, flattened', () {
      final tiles = _inTheEditor(_images(4)).tiles;

      check(
        tiles.map(
          (tile) => int.parse(tile.attachment.ciphertextHash.substring(56)),
        ),
      ).deepEquals([4, 3, 2, 1]);
    });

    test('and the width-free answer the editor hands it agrees, tile for '
        'tile', () {
      // The route the editor pushes has no width to pack at, so it asks for
      // the order alone. Two derivations of one rule is exactly the shape
      // that drifts, and the symptom would be a viewer that opens on the
      // wrong picture.
      for (final attachments in [
        _images(1),
        _images(4),
        _images(7),
        [
          _image(1),
          const NoteAttachment(ciphertextHash: 'a', mime: 'audio/mp4'),
          _image(2),
          _image(3, width: 100, height: 0),
        ],
      ]) {
        check(attachmentsInCollageOrder(attachments)).deepEquals(
          _inTheEditor(attachments).tiles.map((tile) => tile.attachment),
        );
      }
    });
  });
}
