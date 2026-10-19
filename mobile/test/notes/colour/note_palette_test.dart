import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/notes/colour/note_palette.dart';

/// Fills no rule produced: what this file checks is which of the core's
/// answers the shell paints, never what the answer is (the core's own
/// tests hold that).
const _light = Fill(surface: 0x112233, control: 0x445566);
const _dark = Fill(surface: 0x778899, control: 0xAABBCC);

/// A note's colour is the core's answer; the shell only picks the
/// brightness it is drawing and makes a `Color` of it.
void main() {
  for (final (kind, colour) in [
    ('a swatch', const NoteColour.swatch(index: 3, light: _light, dark: _dark)),
    ('an imported colour', const NoteColour.shade(light: _light, dark: _dark)),
  ]) {
    test('$kind paints its light fill in light and its dark one in dark', () {
      final light = NotePalette.paintOf(colour, Brightness.light);
      final dark = NotePalette.paintOf(colour, Brightness.dark);

      check(light).equals((
        surface: const Color(0xFF112233),
        control: const Color(0xFF445566),
      ));
      check(dark).equals((
        surface: const Color(0xFF778899),
        control: const Color(0xFFAABBCC),
      ));
    });
  }

  for (final (kind, colour) in [
    ('Default', null),
    ('an unreadable colour', const NoteColour.unreadable()),
  ]) {
    test('$kind paints nothing of its own in either brightness', () {
      for (final brightness in Brightness.values) {
        check(NotePalette.paintOf(colour, brightness)).isNull();
      }
    });
  }
}
