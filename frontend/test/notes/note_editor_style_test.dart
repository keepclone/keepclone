import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/theme/app_theme.dart';
import 'package:keepclone/notes/presentation/note_editor/note_editor_style.dart';

void main() {
  test('a note runs the full width of its screen', () {
    final style = noteEditorStyle(AppTheme.light());

    // AppFlowy's desktop default is 100px each side, which turns a note into
    // a narrow centred column and wastes most of a phone's width.
    check(style.padding.left).equals(0);
    check(style.padding.right).equals(0);
  });

  test('body text follows the theme rather than a hardcoded black', () {
    final dark = noteEditorStyle(AppTheme.dark());

    // The app follows ThemeMode.system, so the packaged default would render
    // note text black-on-dark and make it unreadable.
    final color = dark.textStyleConfiguration.text.color;
    check(color).isNotNull().not((it) => it.equals(Colors.black));
    check(color).equals(AppTheme.dark().textTheme.bodyLarge?.color);
  });

  test('light and dark produce different body text colours', () {
    final light = noteEditorStyle(AppTheme.light());
    final dark = noteEditorStyle(AppTheme.dark());

    check(
      light.textStyleConfiguration.text.color,
    ).not((it) => it.equals(dark.textStyleConfiguration.text.color));
  });

  test('cursor and selection are seeded from the colour scheme', () {
    final theme = AppTheme.light();

    final style = noteEditorStyle(theme);

    check(style.cursorColor).equals(theme.colorScheme.primary);
    check(style.selectionColor.a).isGreaterThan(0);
  });
}
