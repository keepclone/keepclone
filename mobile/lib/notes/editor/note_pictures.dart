import 'dart:developer' as developer;

import 'package:flutter/material.dart';

import '../../core/core_bindings.dart';
import '../../core/core_client.dart';
import '../../sync/sync_presence.dart';
import '../pictures/attach_pictures.dart';
import '../pictures/attachment_box_plan.dart';
import '../pictures/attachment_grid.dart';
import '../pictures/attachment_viewer.dart';
import '../pictures/picking/picked_picture.dart';
import '../pictures/picking/picture_picker.dart';
import '../pictures/picture_arrivals.dart';
import '../pictures/picture_source.dart';
import 'open_note_editor.dart';

/// The note's pictures above its title, edge to edge, every row of
/// them: a note of twenty pictures is a tall header, not a cut one.
///
/// The packing is the card's, measured at the width the editor has,
/// so the editor and the card never disagree about the same note.
class NoteCollage extends StatelessWidget {
  const NoteCollage({
    required this.attachments,
    required this.onOpen,
    super.key,
  });

  /// Between the collage and the title: the card's padding,
  /// `NoteCardGeometry.padding`, which is where a card's title sits
  /// below its own collage, so the two surfaces agree.
  static const gap = 12.0;

  final List<CardAttachment> attachments;
  final void Function(int index) onOpen;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final plan = AttachmentBoxPlan.measure(
          attachments,
          width: constraints.maxWidth,
          maxRows: attachments.length,
        );
        if (plan.rows.isEmpty) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(bottom: gap),
          child: AttachmentGrid(plan: plan, onOpen: onOpen),
        );
      },
    );
  }
}

/// Opens the viewer on the picture at [index] of the drawn order.
///
/// The route is rebuilt from [editor] rather than handed a snapshot:
/// deleting the picture on screen shortens what the viewer swipes, a
/// mark that moved moves there too, and losing the last picture closes
/// it. A [PictureSource] is mounted over it again from [core],
/// [arrivals] and [presence], because a pushed route is not under the
/// one that pushed it.
///
/// A note that takes no edits offers no deletion — the rule every other
/// control on the editor follows, read again on every rebuild so a note
/// trashed elsewhere while the viewer is up loses its Delete.
Future<void> openPictureViewer(
  BuildContext context, {
  required OpenNoteEditor editor,
  required CoreClient core,
  required PictureArrivals arrivals,
  required SyncPresence? presence,
  required int index,
}) {
  return Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => PictureSource(
        core: core,
        arrivals: arrivals,
        presence: presence,
        child: ListenableBuilder(
          listenable: editor,
          builder: (context, _) => AttachmentViewer(
            attachments: picturesInCollageOrder(editor.attachments),
            initialIndex: index,
            onRemove: editor.acceptsEdits
                ? (picture) => _remove(context, editor, picture)
                : null,
          ),
        ),
      ),
    ),
  );
}

Future<void> _remove(
  BuildContext context,
  OpenNoteEditor editor,
  CardAttachment picture,
) async {
  final Failure? refused;
  try {
    refused = await editor.removeAttachment(picture.hash);
  } on Object catch (error, stackTrace) {
    _log('could not delete a picture', error, stackTrace);
    if (context.mounted) _say(context, 'That picture could not be deleted.');
    return;
  }
  if (refused != null && context.mounted) {
    _say(context, 'That picture could not be deleted.');
  }
}

/// Puts pictures on the note, from the camera or from the gallery, and
/// says what did not go on.
///
/// **Picking and attaching fail differently**, so they are said
/// differently: the device refusing its camera is one sentence about the
/// pick; a picture the core will not take is a sentence about that
/// picture, and the ones beside it still land. Coming back with nothing
/// is neither and says nothing.
Future<void> addPictures(
  BuildContext context, {
  required OpenNoteEditor editor,
  required PicturePicker picker,
  required bool fromTheCamera,
}) async {
  final List<Picked> pictures;
  try {
    pictures = fromTheCamera
        ? [?await picker.takePhoto()]
        : await picker.pickFromGallery();
  } on PickingDeclined {
    if (!context.mounted) return;
    _say(
      context,
      fromTheCamera
          ? 'Camera access was declined.'
          : 'Access to your pictures was declined.',
    );
    return;
  } on Object catch (error, stackTrace) {
    _log('could not ask for a picture', error, stackTrace);
    if (!context.mounted) return;
    _say(
      context,
      fromTheCamera
          ? 'The camera could not be opened.'
          : 'Your pictures could not be opened.',
    );
    return;
  }
  final refusal = await attachPictures(
    pictures,
    (picture) => editor.attachPicture(
      bytes: picture.bytes,
      width: picture.width,
      height: picture.height,
      mime: picture.mime,
    ),
  );
  if (refusal != null && context.mounted) _say(context, refusal);
}

/// A pick outlives the frame that opened it — the person can leave the
/// note while the camera is up — so every caller checks first.
void _say(BuildContext context, String sentence) {
  ScaffoldMessenger.of(context)
    ..removeCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(sentence)));
}

void _log(String what, Object error, StackTrace stackTrace) => developer.log(
  what,
  name: 'NotePictures',
  level: 1000,
  error: error,
  stackTrace: stackTrace,
);
