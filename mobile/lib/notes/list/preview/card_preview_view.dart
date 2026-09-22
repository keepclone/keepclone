import 'package:flutter/material.dart';

import 'card_preview_plan.dart';

/// A note's own text, as its card draws it: the rows of a
/// [CardPreviewPlan], and not one measurement of its own.
///
/// **Everything it needs was worked out before it was built.** Which
/// rows there are, how many lines each may take and how wide its text
/// lays out are the plan's, so the card the list packed and the card the
/// list drew are the same card (`../layout/note_card_metrics.dart`).
///
/// **A box here is a glyph, not a control.** A tap anywhere on the card
/// opens the note, and there is nothing on the preview that answers a
/// tap of its own. Every box drawn is unticked by construction — a
/// ticked item is counted by the core and never sent as a line — and it
/// still says what it is, because a checklist that read out as a run of
/// sentences would be a different card for a screen reader than for an
/// eye.
class CardPreviewView extends StatelessWidget {
  const CardPreviewView({super.key, required this.plan});

  final CardPreviewPlan plan;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      // Stretched rather than started, so each row lays its text out
      // across exactly the width the plan measured it at.
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final row in plan.rows) _PreviewRowView(plan: plan, row: row),
      ],
    );
  }
}

class _PreviewRowView extends StatelessWidget {
  const _PreviewRowView({required this.plan, required this.row});

  final CardPreviewPlan plan;
  final CardPreviewRow row;

  @override
  Widget build(BuildContext context) {
    final text = Text.rich(
      row.span,
      maxLines: row.maxLines,
      overflow: TextOverflow.ellipsis,
    );
    if (!row.box) return text;
    return Row(
      // The box sits beside the item's first line rather than in the
      // middle of an item that wrapped, which is where the editor puts
      // it too.
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (row.indented) SizedBox(width: plan.indentStep),
        Padding(
          padding: EdgeInsets.only(right: plan.boxGap),
          child: SizedBox(
            width: plan.boxColumn,
            child: Semantics(
              container: true,
              checked: false,
              label: 'Checkbox',
              child: Icon(
                Icons.check_box_outline_blank,
                size: plan.boxGlyph,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
        Expanded(child: text),
      ],
    );
  }
}
