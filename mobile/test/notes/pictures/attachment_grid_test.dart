import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/notes/pictures/attachment_box_plan.dart';
import 'package:keepclone/notes/pictures/attachment_grid.dart';
import 'package:keepclone/notes/pictures/attachment_tile.dart';

import 'picture_fixture.dart';

final _four = [picture('1'), picture('2'), picture('3'), picture('4')];

/// [count] pictures, added in order, each named by its place in the
/// record: '1' is the oldest.
List<CardAttachment> _numbered(int count) => [
  for (var number = 1; number <= count; number++) picture('$number'),
];

/// The plan's rows as the names of the pictures in them, top first.
List<List<String>> _hashes(AttachmentBoxPlan plan) => [
  for (final row in plan.rows)
    [for (final box in row.boxes) box.attachment.hash],
];

void main() {
  test('four pictures added in order draw newest first, as Keep does', () {
    final plan = AttachmentBoxPlan.measure(_four, width: 300, maxRows: 4);

    check([
      for (final row in plan.rows)
        [for (final box in row.boxes) box.attachment.hash],
    ]).deepEquals([
      ['4'],
      ['3', '2', '1'],
    ]);
  });

  test('the viewer swipes in the order the collage draws', () {
    check(
      picturesInCollageOrder(_four).map((each) => each.hash),
    ).deepEquals(['4', '3', '2', '1']);
  });

  test('the editor draws seven with the newest alone on top', () {
    final seven = _numbered(7);

    final plan = AttachmentBoxPlan.measure(seven, width: 300, maxRows: 7);

    check(_hashes(plan)).deepEquals([
      ['7'],
      ['6', '5', '4'],
      ['3', '2', '1'],
    ]);
    check(
      picturesInCollageOrder(seven).map((each) => each.hash),
    ).deepEquals(['7', '6', '5', '4', '3', '2', '1']);
  });

  group('bounded at two rows', () {
    test('seven draw the newest six, both rows full', () {
      final plan = AttachmentBoxPlan.measure(
        _numbered(7),
        width: 300,
        maxRows: 2,
      );

      check(_hashes(plan)).deepEquals([
        ['7', '6', '5'],
        ['4', '3', '2'],
      ]);
    });

    test('four, five, six, seven and sixty draw four, five, six, six and '
        'six', () {
      final drawn = [
        for (final count in [4, 5, 6, 7, 60])
          _hashes(
            AttachmentBoxPlan.measure(_numbered(count), width: 300, maxRows: 2),
          ).expand((row) => row).length,
      ];

      check(drawn).deepEquals([4, 5, 6, 6, 6]);
    });

    test('only the top row is ever short, and only under six', () {
      for (var count = 1; count <= 13; count++) {
        final rows = _hashes(
          AttachmentBoxPlan.measure(_numbered(count), width: 300, maxRows: 2),
        );
        final full = count >= 6 || count % 3 == 0;

        check(
          because: '$count pictures',
          rows.skip(1).every((row) => row.length == 3),
        ).isTrue();
        check(because: '$count pictures', rows.first.length == 3).equals(full);
      }
    });

    test('a newest picture with no usable shape costs no box', () {
      final seven = [..._numbered(6), picture('7', width: 0, height: 0)];

      final plan = AttachmentBoxPlan.measure(seven, width: 300, maxRows: 2);

      check(_hashes(plan)).deepEquals([
        ['6', '5', '4'],
        ['3', '2', '1'],
      ]);
    });
  });

  testWidgets('every tile is drawn at exactly the box the plan gave it', (
    tester,
  ) async {
    final plan = AttachmentBoxPlan.measure(_four, width: 300, maxRows: 4);

    await pumpUnderSource(tester, PictureCore(), AttachmentGrid(plan: plan));

    final drawn = [
      for (final tile in find.byType(AttachmentTile).evaluate())
        tester.getSize(find.byWidget(tile.widget)),
    ];
    check(drawn).deepEquals([
      for (final row in plan.rows)
        for (final box in row.boxes) box.size,
    ]);
    check(
      tester.getSize(find.byType(AttachmentGrid)).height,
    ).equals(plan.height);
  });

  testWidgets('a tap opens the picture at its place in the drawn order', (
    tester,
  ) async {
    final plan = AttachmentBoxPlan.measure(_four, width: 300, maxRows: 4);
    int? opened;

    await pumpUnderSource(
      tester,
      PictureCore(),
      AttachmentGrid(plan: plan, onOpen: (index) => opened = index),
    );
    await tester.tap(find.byType(AttachmentTile).at(2));

    check(opened).equals(2);
  });

  testWidgets('every tile waits on the surface the grid was handed', (
    tester,
  ) async {
    const surface = Color(0xFF3A7486);
    final plan = AttachmentBoxPlan.measure(_four, width: 300, maxRows: 4);

    await pumpUnderSource(
      tester,
      PictureCore(),
      AttachmentGrid(plan: plan, surface: surface),
    );

    final fills = [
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
    check(fills).deepEquals(List.filled(_four.length, surface));
  });

  testWidgets('a tile with nowhere to go is no button', (tester) async {
    final plan = AttachmentBoxPlan.measure(_four, width: 300, maxRows: 4);

    await pumpUnderSource(tester, PictureCore(), AttachmentGrid(plan: plan));

    expect(find.bySemanticsLabel('Open image'), findsNothing);
  });
}
