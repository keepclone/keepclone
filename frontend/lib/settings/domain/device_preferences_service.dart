import 'package:flutter/material.dart' show ThemeMode;

import '../../core/database/key_value_table.dart';
import '../../notes/domain/note_sort_direction.dart';
import '../../notes/domain/note_sort_order.dart';
import '../../notes/domain/notes_list_preferences.dart';
import '../data/device_preferences.dart';

/// What this installation prefers, as opposed to what the account has
/// settled.
///
/// The theme, whether the trash's retention banner has been read, and how the
/// notes list is arranged. All of them describe the device: a phone can be
/// dark while a desktop is light, as Keep has it; a banner dismissed here has
/// not been read anywhere else; and how the notes are laid out on this screen
/// is not a fact about the account's notes.
///
/// This is the slice's one door to them, and it is a **second service beside
/// `SettingsService`, never a method on it**: every write through that one
/// marks the account's settings record dirty, and a device preference must
/// tell the account nothing
/// (`frontend/doc/architecture/settings-and-bootstrap.md`). It holds no
/// `RecordGateway` for the same reason, so there is nothing here that could
/// come to push a record.
///
/// The rows are `DevicePreferences`'; what a key means and what an
/// unrecognised value degrades to is here, so a preference has one reading
/// rather than one per caller.
///
/// The two kinds differ in what signing out does to them, and the key file
/// says which is which (`core/database/key_value_table.dart`): the theme
/// survives, because the account leaving the device does not change which
/// screen the user is looking at, while the banner's dismissal and the
/// list's arrangement do not, because both state something about the account
/// that the next one on this device has never been told.
class DevicePreferencesService {
  DevicePreferencesService(this._preferences);

  final DevicePreferences _preferences;

  /// The theme this device has been told to use, or [ThemeMode.system] when
  /// nobody has said.
  ///
  /// Read once before the first frame, so a cold start paints the chosen
  /// theme rather than flashing the system one on the way to it.
  Future<ThemeMode> themeMode() async =>
      _themeModeOf(await _preferences.value(themeModeKey));

  /// The theme, and every later state of it, so a change takes effect
  /// without a restart.
  Stream<ThemeMode> watchThemeMode() =>
      _preferences.watchValue(themeModeKey).map(_themeModeOf);

  Future<void> setThemeMode(ThemeMode mode) =>
      _preferences.setValue(themeModeKey, mode.name);

  /// Whether the trash's retention banner has been dismissed here, and every
  /// later state of it.
  ///
  /// Watched rather than read once so the banner disappears on the tap that
  /// dismissed it, without the screen keeping a second copy of the answer.
  /// No row means nobody has dismissed it, which is the state of every
  /// installation that has not opened the trash.
  Stream<bool> watchTrashBannerDismissed() => _preferences
      .watchValue(trashBannerDismissedKey)
      .map((value) => value == 'true');

  Future<void> dismissTrashBanner() =>
      _preferences.setValue(trashBannerDismissedKey, 'true');

  /// How the notes list was left: its order, the way that order runs, and its
  /// column count, resolved against the defaults.
  ///
  /// Read once rather than watched. The list is the only thing that writes
  /// these, so a stream would be a second source of truth racing the state
  /// the cubit already emits.
  Future<NotesListPreferences> notesListPreferences() async {
    final stored = await _preferences.valuesOf({
      notesSortOrderKey,
      notesSortDirectionKey,
      notesColumnCountKey,
    });
    return NotesListPreferences.fromStored(
      order: stored[notesSortOrderKey],
      direction: stored[notesSortDirectionKey],
      columnCount: stored[notesColumnCountKey],
    );
  }

  /// Remembers the order the list was put in, and which way it runs.
  ///
  /// Both are written as they were chosen. The rule that a direction has to
  /// be one its order actually has lives in the *read*
  /// (`NotesListPreferences.fromStored`), because that is the side which also
  /// has to survive a row a later release wrote; stating it here as well
  /// would be a second place for it to be stated differently.
  Future<void> setNotesListOrder(
    NoteSortOrder order,
    NoteSortDirection direction,
  ) async {
    await _preferences.setValue(notesSortOrderKey, order.name);
    await _preferences.setValue(notesSortDirectionKey, direction.name);
  }

  Future<void> setNotesListColumnCount(int count) =>
      _preferences.setValue(notesColumnCountKey, count.toString());

  /// Anything unrecognised reads as "follow the system".
  ///
  /// A row written by a build that offered a mode this one does not is the
  /// only way to get here, and falling back to the platform's answer shows
  /// the user a usable screen rather than refusing to start over a
  /// preference.
  ThemeMode _themeModeOf(String? stored) => ThemeMode.values.firstWhere(
    (mode) => mode.name == stored,
    orElse: () => ThemeMode.system,
  );
}
