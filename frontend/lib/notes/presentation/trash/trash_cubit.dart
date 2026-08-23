import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../settings/domain/client_settings.dart';
import '../../../settings/domain/device_preferences_service.dart';
import '../../../settings/domain/settings_service.dart';
import '../../domain/note_list_item.dart';
import '../../domain/note_service.dart';
import 'trash_state.dart';

/// The trash, the window it runs on, and whether the banner has been read.
///
/// All four are watched rather than read once. The notes have to be: a
/// restore or a delete-forever is meant to empty the card out from under the
/// user, and both are ordinary writes to rows this stream already follows.
/// The window has to be because it is the account's and another device can
/// change it. The dismissal has to be so that tapping "Got it" removes the
/// banner without this screen keeping a second copy of the answer. And the
/// history dependencies have to be because the note that ends one of them is
/// somewhere else entirely — trashing the last copy has to take the line off
/// a card on this screen.
class TrashCubit extends Cubit<TrashState> {
  TrashCubit({
    required NoteService noteService,
    required SettingsService settingsService,
    required DevicePreferencesService devicePreferencesService,
  }) : _notes = noteService,
       _preferences = devicePreferencesService,
       super(
         TrashState(
           notes: const [],
           trashWindow: settingsService.current.trashWindow,
           // Corrected by the first event of the stream below, which arrives
           // before anything can be tapped. Starting dismissed would flash
           // the banner away on an installation that had read it; starting
           // undismissed shows it for one frame on one that had.
           bannerDismissed: true,
           historyDependents: const {},
         ),
       ) {
    _notesSubscription = _notes.watchTrash().listen(_onNotes);
    _settingsSubscription = settingsService.watch().listen(_onSettings);
    _bannerSubscription = _preferences.watchTrashBannerDismissed().listen(
      _onBannerDismissed,
    );
    _dependentsSubscription = _notes.watchHistoryDependentCounts().listen(
      _onHistoryDependents,
    );
  }

  final NoteService _notes;
  final DevicePreferencesService _preferences;

  late final StreamSubscription<List<NoteListItem>> _notesSubscription;
  late final StreamSubscription<ClientSettings> _settingsSubscription;
  late final StreamSubscription<bool> _bannerSubscription;
  late final StreamSubscription<Map<String, int>> _dependentsSubscription;

  void _onNotes(List<NoteListItem> notes) => emit(state.copyWith(notes: notes));

  void _onSettings(ClientSettings settings) =>
      emit(state.copyWith(trashWindow: settings.trashWindow));

  void _onBannerDismissed(bool dismissed) =>
      emit(state.copyWith(bannerDismissed: dismissed));

  void _onHistoryDependents(Map<String, int> counts) =>
      emit(state.copyWith(historyDependents: counts));

  /// How many live notes would lose their past if every note named went for
  /// good, which is what the two questions on this screen have to say
  /// (`doc/adr/0027-fork-detection-and-resolution.md` §4).
  ///
  /// Read rather than taken from [state], because emptying the trash asks
  /// about several notes at once and one live copy can hold its past under
  /// two of them — a sum of the per-note counts would count it twice.
  Future<int> countHistoryDependentsOf(Iterable<String> noteIds) =>
      _notes.countHistoryDependentsOf(noteIds);

  Future<void> dismissBanner() => _preferences.dismissTrashBanner();

  /// Puts a note back where it came from, clearing the stamp and queueing a
  /// snapshot of its own -- which is what carries the restore to the other
  /// devices.
  Future<void> restore(String noteId) => _notes.restore(noteId);

  /// Asks the account to drop the note now rather than at the end of its
  /// window. The delete goes out on the next flush.
  Future<void> deleteForever(String noteId) => _notes.deleteForever(noteId);

  Future<void> emptyTrash() => _notes.emptyTrash();

  @override
  Future<void> close() {
    unawaited(_notesSubscription.cancel());
    unawaited(_settingsSubscription.cancel());
    unawaited(_bannerSubscription.cancel());
    unawaited(_dependentsSubscription.cancel());
    return super.close();
  }
}
