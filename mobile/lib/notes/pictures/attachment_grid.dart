import 'package:flutter/material.dart';

import '../../core/core_bindings.dart';
import 'attachment_box_plan.dart';
import 'attachment_tile.dart';

/// A note's pictures, as [AttachmentBoxPlan] packed them.
///
/// **It measures nothing and stretches nothing.** Every tile is a box
/// of exactly the plan's size, in a `Column` of `Row`s — the order the
/// plan stacked its heights in — so what is drawn is what was planned.
/// A flexible child, an aspect box or a grid would divide the space by
/// numbers of its own.
class AttachmentGrid extends StatelessWidget {
  const AttachmentGrid({
    required this.plan,
    this.onOpen,
    this.surface,
    super.key,
  });

  final AttachmentBoxPlan plan;

  /// Opens the viewer on the tile at that place in the drawn order
  /// ([picturesInCollageOrder]), or null where a tile answers no tap.
  final void Function(int index)? onOpen;

  /// What every tile wears while it is not a picture:
  /// [AttachmentTile.surface].
  final Color? surface;

  @override
  Widget build(BuildContext context) {
    final open = onOpen;
    final surface = this.surface;
    var index = 0;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var row = 0; row < plan.rows.length; row++) ...[
          if (row > 0) const SizedBox(height: AttachmentBoxGeometry.gap),
          Row(
            children: [
              for (final (at, box) in plan.rows[row].boxes.indexed) ...[
                if (at > 0) const SizedBox(width: AttachmentBoxGeometry.gap),
                _tile(box, index++, open, surface),
              ],
            ],
          ),
        ],
      ],
    );
  }

  static Widget _tile(
    AttachmentBox box,
    int index,
    void Function(int index)? open,
    Color? surface,
  ) => AttachmentTile(
    attachment: box.attachment,
    size: box.size,
    onTap: open == null ? null : () => open(index),
    surface: surface,
  );
}

/// The pictures of [attachments] in the order a collage draws them:
/// newest first, row by row. The viewer swipes in this order, so the
/// picture a tap opened is the one the tile showed.
///
/// It is the plan's own packing read back, never a second copy of the
/// rule. The width is immaterial to the order.
List<CardAttachment> picturesInCollageOrder(List<CardAttachment> attachments) {
  final plan = AttachmentBoxPlan.measure(
    attachments,
    width: 1,
    maxRows: attachments.length,
  );
  return [
    for (final row in plan.rows)
      for (final box in row.boxes) box.attachment,
  ];
}
