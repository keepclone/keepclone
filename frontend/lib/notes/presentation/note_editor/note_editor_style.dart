import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';

/// The editor's appearance, derived from the app theme.
///
/// AppFlowy's `EditorStyle.desktop()` defaults are built for a document app,
/// not a Keep-style note, and two of them are wrong here:
///
/// - **Padding** defaults to 100px on each side, which turns a note into a
///   narrow centred column and wastes most of a phone's width. A note runs
///   the full width of its screen; the surrounding [Padding] in
///   `note_editor_screen.dart` supplies the only horizontal inset.
/// - **Text colour** is hardcoded to `Colors.black`. The app follows
///   `ThemeMode.system`, so that renders body text black-on-dark in dark
///   mode -- effectively invisible.
///
/// Cursor and selection default to a fixed cyan, which ignores the seeded
/// scheme, so they are themed here too.
///
/// Takes [ThemeData] rather than a `BuildContext` so it can be checked
/// directly, without pumping a widget tree.
EditorStyle noteEditorStyle(ThemeData theme) {
  return EditorStyle.desktop(
    padding: const EdgeInsets.symmetric(vertical: 8),
    cursorColor: theme.colorScheme.primary,
    selectionColor: theme.colorScheme.primary.withValues(alpha: 0.3),
    textStyleConfiguration: TextStyleConfiguration(
      text:
          theme.textTheme.bodyLarge ??
          TextStyle(fontSize: 16, color: theme.colorScheme.onSurface),
    ),
  );
}
