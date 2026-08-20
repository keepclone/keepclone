import 'dart:async';

import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../notes/domain/note_service.dart';
import '../domain/client_settings.dart';
import '../domain/device_preferences_service.dart';
import '../domain/settings_service.dart';
import 'settings_state.dart';

/// The settings screen's state: the account's two settings, and this
/// device's theme.
///
/// Both sources are watched rather than read once, so a value another device
/// changed appears while this screen is open, and so the screen never has to
/// re-read what it just wrote.
class SettingsCubit extends Cubit<SettingsState> {
  SettingsCubit({
    required SettingsService settingsService,
    required DevicePreferencesService devicePreferencesService,
    required NoteService noteService,
  }) : _settings = settingsService,
       _preferences = devicePreferencesService,
       _notes = noteService,
       super(
         SettingsState(
           trashWindow: settingsService.current.trashWindow,
           snapshotCadence: settingsService.current.snapshotCadence,
           // Corrected by the first event of the stream below, which arrives
           // before anything can be tapped. The account's two settings are
           // seeded from the service's cached value instead, because it has
           // one and this does not.
           themeMode: ThemeMode.system,
         ),
       ) {
    _settingsSubscription = _settings.watch().listen(_onSettings);
    _themeSubscription = _preferences.watchThemeMode().listen(_onThemeMode);
  }

  final SettingsService _settings;
  final DevicePreferencesService _preferences;
  final NoteService _notes;

  late final StreamSubscription<ClientSettings> _settingsSubscription;
  late final StreamSubscription<ThemeMode> _themeSubscription;

  void _onSettings(ClientSettings settings) => emit(
    state.copyWith(
      trashWindow: settings.trashWindow,
      snapshotCadence: settings.snapshotCadence,
    ),
  );

  void _onThemeMode(ThemeMode mode) => emit(state.copyWith(themeMode: mode));

  /// Whether [window] would cut the trash short rather than lengthen it.
  ///
  /// Only that direction can cost the user anything, and it is what the
  /// screen asks about before writing.
  bool shortensTrashWindow(Duration window) => window < state.trashWindow;

  /// How many trashed notes a window of [window] would already have expired,
  /// which is what the confirmation names.
  Future<int> notesDueUnder(Duration window) => _notes.notesDueUnder(window);

  Future<void> setTrashWindow(Duration window) =>
      _settings.setTrashWindow(window);

  Future<void> setSnapshotCadence(Duration cadence) =>
      _settings.setSnapshotCadence(cadence);

  /// Device-local, and deliberately not on [SettingsService]: every write
  /// there marks the account's settings record dirty, and the theme is this
  /// installation's business
  /// (`settings/domain/device_preferences_service.dart`).
  Future<void> setThemeMode(ThemeMode mode) => _preferences.setThemeMode(mode);

  @override
  Future<void> close() {
    unawaited(_settingsSubscription.cancel());
    unawaited(_themeSubscription.cancel());
    return super.close();
  }
}
