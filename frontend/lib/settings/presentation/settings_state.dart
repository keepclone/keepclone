import 'package:flutter/material.dart' show ThemeMode;
import 'package:freezed_annotation/freezed_annotation.dart';

part '../../_gen/settings/presentation/settings_state.freezed.dart';

/// What the settings screen shows.
///
/// Three values from two sources, deliberately flattened into one state: two
/// of them belong to the account and travel in the settings record, and the
/// theme belongs to this device and never leaves it. Which is which is a fact
/// about where they are written, not about how they are displayed
/// (`frontend/doc/architecture/settings-and-bootstrap.md`).
@freezed
abstract class SettingsState with _$SettingsState {
  const factory SettingsState({
    /// How long a trashed note is kept before the account may drop it.
    required Duration trashWindow,

    /// How long a record stays quiet before its snapshot is taken.
    required Duration snapshotCadence,

    /// Whether this device forces light or dark, or follows the system.
    required ThemeMode themeMode,
  }) = _SettingsState;
}
