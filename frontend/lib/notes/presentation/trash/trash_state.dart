import 'package:freezed_annotation/freezed_annotation.dart';

import '../../domain/note_list_item.dart';

part '../../../_gen/notes/presentation/trash/trash_state.freezed.dart';

/// What the trash screen shows.
///
/// Four values from four sources: the trashed notes, the account's retention
/// window, whether this device has read the banner stating it, and which of
/// the notes hold history that live notes still depend on. The window is here
/// rather than read where the banner is built so that one changed on another
/// device reaches the sentence without the screen asking.
@freezed
abstract class TrashState with _$TrashState {
  const factory TrashState({
    /// The notes in the trash, newest first, each with the preview its card
    /// draws beside it. A note already asked to be deleted forever is not
    /// among them: as far as the user is concerned it is gone, and its row
    /// only survives until the delete reaches the account.
    required List<NoteListItem> notes,

    /// How long a trashed note is kept, which is the whole of what the banner
    /// says.
    required Duration trashWindow,

    /// Whether the banner has been dismissed on this device.
    required bool bannerDismissed,

    /// How many live notes hold their past under each trashed note, for the
    /// ones any do. A note nothing forked off is simply absent
    /// (`doc/adr/0027-fork-detection-and-resolution.md` §4).
    ///
    /// Watched rather than read with the card, because the answer changes
    /// under an open trash: trashing the last copy elsewhere in the app has
    /// to take the line off this card, and nothing else would say so.
    required Map<String, int> historyDependents,
  }) = _TrashState;
}
