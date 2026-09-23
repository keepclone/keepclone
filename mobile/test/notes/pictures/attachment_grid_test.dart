import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/pictures/attachment_box_plan.dart';
import 'package:keepclone/notes/pictures/attachment_grid.dart';
import 'package:keepclone/notes/pictures/attachment_tile.dart';

import 'picture_fixture.dart';

final _four = [picture('1'), picture('2'), picture('3'), picture('4')];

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

  testWidgets('a tile with nowhere to go is no button', (tester) async {
    final plan = AttachmentBoxPlan.measure(_four, width: 300, maxRows: 4);

    await pumpUnderSource(tester, PictureCore(), AttachmentGrid(plan: plan));

    expect(find.bySemanticsLabel('Open image'), findsNothing);
  });
}
