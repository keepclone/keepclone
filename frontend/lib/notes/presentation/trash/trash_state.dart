import 'package:freezed_annotation/freezed_annotation.dart';

import '../../domain/note_list_item.dart';

part '../../../_gen/notes/presentation/trash/trash_state.freezed.dart';

/// What the trash screen shows.
///
/// Three values from three sources: the trashed notes, the account's
/// retention window, and whether this device has read the banner stating it.
/// The window is here rather than read where the banner is built so that one
/// changed on another device reaches the sentence without the screen asking.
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
  }) = _TrashState;
}
