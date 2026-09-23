import 'package:flutter/material.dart';

import 'theme_mode_store.dart';

/// The theme mode the app root paints, and the one way to change it.
///
/// **Held above the phase route**, so no phase change — a sign-out
/// least of all — builds a new one: the welcome and sign-in screens
/// paint the mode the open phase chose. The settings screen is its one
/// writer, and the root learns of a change from that write rather than
/// from the core, which never holds the mode and has nothing to
/// announce.
final class ThemeChoice extends ValueNotifier<ThemeMode> {
  ThemeChoice(super.value, this._store);

  final ThemeModeStore _store;

  /// The choice as the keystore holds it, read before the first frame
  /// so that frame is already in the chosen mode.
  static Future<ThemeChoice> read(ThemeModeStore store) async =>
      ThemeChoice(await store.read(), store);

  /// Paints [mode] at once and keeps it for the next launch.
  ///
  /// The app follows the choice even when the keystore refuses it: the
  /// person asked to see it, and a mode that the next launch will lose
  /// is said by the answer, false, rather than refused on the spot.
  Future<bool> choose(ThemeMode mode) {
    value = mode;
    return _store.write(mode);
  }
}
