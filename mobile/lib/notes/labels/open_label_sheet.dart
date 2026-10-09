import 'package:flutter/widgets.dart';

import '../../core/core_bindings.dart';
import '../../core/core_client.dart';
import 'label_sheet_actions.dart';
import 'widgets/label_sheet.dart';

/// Reads which labels [noteIds] carry, then opens the label sheet over
/// them — the one way the sheet is opened, from a selection or from one
/// note.
///
/// Answers the sentence the caller says when the read failed, in which
/// case no sheet opened; null once an opened sheet has closed. The read
/// comes first so the sheet is never drawn with marks nobody answered,
/// and so a label made elsewhere since is listed.
///
/// [core] is the caller's own client, never a wrapped one: what each
/// write raises reaches the caller's screens as the core raised it.
///
/// The sheet opens only while the caller's route is still the top one:
/// back, or the open phase ending, can pop it during the read, and a
/// popped route stays mounted through its exit animation.
Future<String?> openLabelSheet(
  BuildContext context, {
  required CoreClient core,
  required List<String> noteIds,
  required RunOverNotes run,
}) async {
  final actions = LabelSheetActions(core: core, noteIds: noteIds, run: run);
  final route = ModalRoute.of(context);
  final List<CarriedLabel> labels;
  try {
    labels = await actions.read();
  } on Object catch (error) {
    return LabelSheetActions.readRefused(error);
  }
  if (!context.mounted) return null;
  if (route != null && !route.isCurrent) return null;
  await showLabelSheet(context, actions: actions, labels: labels);
  return null;
}
