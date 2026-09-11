import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/theme/app_theme.dart';
import 'package:keepclone/core/theme/note_palette.dart';
import 'package:keepclone/notes/presentation/labels/labels_screen.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/add_to_note_sheet.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/editor_bottom_bar.dart';
import 'package:keepclone/notes/presentation/note_editor/widgets/note_actions_sheet.dart';

import '../support/test_harness.dart';

void main() {
  Future<void> showBar(
    WidgetTester tester,
    TestHarness harness, {
    String noteId = 'note-1',
    DateTime? lastEditedAt,
    bool canUndo = false,
    bool canRedo = false,
    bool canFormat = true,
    bool readOnly = false,
    VoidCallback? onUndo,
    VoidCallback? onRedo,
    VoidCallback? onMarkup,
    VoidCallback? onDelete,
    String? colour,
    ValueChanged<String?>? onColourChosen,
    ValueChanged<NoteAddition>? onAddition,
    Set<NoteAddition> omittedAdditions = const {},
    Color? noteColour,
    double gestureInset = 0,
  }) async {
    final bar = EditorBottomBar(
      noteId: noteId,
      lastEditedAt: lastEditedAt ?? DateTime.now(),
      canUndo: canUndo,
      canRedo: canRedo,
      canFormat: canFormat,
      onUndo: onUndo ?? () {},
      onRedo: onRedo ?? () {},
      onMarkup: onMarkup ?? () {},
      onDelete: onDelete ?? () {},
      colour: colour,
      noteColour: noteColour,
      onColourChosen: onColourChosen ?? (_) {},
      onAddition: onAddition ?? (_) {},
      omittedAdditions: omittedAdditions,
      readOnly: readOnly,
    );
    await tester.pumpWidget(
      harness.wrap(
        Scaffold(
          bottomNavigationBar: MediaQuery(
            data: MediaQueryData(
              padding: EdgeInsets.only(bottom: gestureInset),
            ),
            child: bar,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// The `Material` a control paints its chrome with.
  ///
  /// The rendered surface rather than a `ButtonStyle` resolved by hand:
  /// `ButtonStyleButton.build` puts the fill and the shape on exactly this
  /// widget, so reading it cannot agree with a theme that never reached the
  /// screen. There is one per control.
  Material chromeOf(WidgetTester tester, String tooltip) {
    final button = find.ancestor(
      of: find.byTooltip(tooltip),
      matching: find.byType(IconButton),
    );
    final surface = find.descendant(
      of: button,
      matching: find.byType(Material),
    );
    return tester.widget<Material>(surface.first);
  }

  /// The colour an icon is actually drawn in: an `IconButton` states it on
  /// the `IconTheme` it wraps its child in, never on the `Icon` itself.
  Color? iconColourOf(WidgetTester tester, IconData glyph) {
    final themes = find.ancestor(
      of: find.byIcon(glyph),
      matching: find.byType(IconTheme),
    );
    return tester.widget<IconTheme>(themes.first).data.color;
  }

  Rect controlRect(WidgetTester tester, String tooltip) {
    final button = find.ancestor(
      of: find.byTooltip(tooltip),
      matching: find.byType(IconButton),
    );
    return tester.getRect(button);
  }

  /// The titles of the sheet currently on screen, in the order it lists them.
  List<String?> entriesOf(WidgetTester tester) => tester
      .widgetList<ListTile>(find.byType(ListTile))
      .map((tile) => (tile.title! as Text).data)
      .toList(growable: false);

  double leftEdgeOf(WidgetTester tester, IconData glyph) =>
      tester.getTopLeft(find.byIcon(glyph)).dx;

  testWithHarness(
    'the bar reads add, colour, markup, undo, redo, more from the left',
    (tester, harness) async {
      await showBar(tester, harness, canUndo: true, canRedo: true);

      check(leftEdgeOf(tester, Icons.add_box_outlined)) //
          .isLessThan(leftEdgeOf(tester, Icons.palette_outlined));
      check(leftEdgeOf(tester, Icons.palette_outlined)) //
          .isLessThan(leftEdgeOf(tester, Icons.text_format));
      check(leftEdgeOf(tester, Icons.text_format)) //
          .isLessThan(leftEdgeOf(tester, Icons.undo));
      check(leftEdgeOf(tester, Icons.undo)) //
          .isLessThan(leftEdgeOf(tester, Icons.redo));
      check(leftEdgeOf(tester, Icons.redo)) //
          .isLessThan(leftEdgeOf(tester, Icons.more_vert));
    },
  );

  group('the chrome is on the controls, not on the strip', () {
    final colours = AppTheme.light().colorScheme;

    testWithHarness('the strip paints no surface of its own', (
      tester,
      harness,
    ) async {
      // Once the strip floats above the keyboard (`B014`), a filled bar
      // across the screen is a band of colour between the note and the
      // keyboard, and the controls in it read as part of the band.
      await showBar(tester, harness, canUndo: true, canRedo: true);

      check(find.byType(BottomAppBar).evaluate()).isEmpty();
      // The only surfaces left in the strip are the six controls' own, so
      // nothing is painting behind them.
      final strip = find.byType(EditorBottomBar);
      final controls = find.descendant(
        of: strip,
        matching: find.byType(IconButton),
      );
      final surfaces = find.descendant(
        of: strip,
        matching: find.byType(Material),
      );
      check(controls.evaluate()).length.equals(6);
      check(surfaces.evaluate()).length.equals(6);
    });

    testWithHarness('and every control on it is a filled circle', (
      tester,
      harness,
    ) async {
      await showBar(tester, harness, canUndo: true, canRedo: true);

      const row = ['Add', 'Colour', 'Formatting', 'Undo', 'Redo', 'More'];
      for (final control in row) {
        final chrome = chromeOf(tester, control);

        check(chrome.shape, because: control).isA<CircleBorder>();
        check(
          chrome.color,
          because: control,
        ).equals(colours.surfaceContainerHighest);
      }
    });

    testWithHarness(
      'a disabled control is filled differently from a live one',
      (tester, harness) async {
        // Disabled loses its chrome rather than its contrast: it paints no
        // fill at all, so the control visibly stops looking pressable.
        // `control_chrome_contrast_test.dart` holds the pair to 4.5:1; this
        // holds it to the right roles.
        //
        // Nothing rather than a near-surface colour, because the strip under
        // these controls paints two different surfaces depending on where the
        // note is scrolled, and a fixed fill would be the wrong one half the
        // time.
        await showBar(tester, harness, readOnly: true);

        check(chromeOf(tester, 'Formatting').color) //
            .equals(Colors.transparent);
        check(chromeOf(tester, 'More').color) //
            .equals(colours.surfaceContainerHighest);
      },
    );

    testWithHarness('on a coloured note every control wears the colour', (
      tester,
      harness,
    ) async {
      // The strip paints nothing on a coloured note, so a fixed
      // `surfaceContainerHighest` here would be the app's grey sitting on the
      // note rather than a step off it (`B025`).
      final coral = NotePalette.swatches.first.light;

      await showBar(tester, harness, canUndo: true, noteColour: coral);

      final expected = NotePalette.controlSurfaceOf(coral, colours);
      for (final control in ['Add', 'Colour', 'Formatting', 'More']) {
        check(
          chromeOf(tester, control).color,
          because: control,
        ).equals(expected);
      }
      check(expected).not((c) => c.equals(colours.surfaceContainerHighest));
    });

    testWithHarness('and a disabled one keeps its fill and dims its icon', (
      tester,
      harness,
    ) async {
      // The other half of "nothing rather than a near-surface colour": the
      // reason a disabled control drops its fill is that the strip under it
      // is two colours depending on the scroll. On a coloured note the strip
      // is only ever the note and the fill is derived from it, so the pill
      // stays and only the glyph fades — which is how Keep draws it.
      final coral = NotePalette.swatches.first.light;

      await showBar(tester, harness, readOnly: true, noteColour: coral);

      check(
        chromeOf(tester, 'Formatting').color,
      ).equals(NotePalette.controlSurfaceOf(coral, colours));
      check(iconColourOf(tester, Icons.text_format)) //
          .equals(colours.onSurfaceVariant);
      check(iconColourOf(tester, Icons.more_vert)) //
          .equals(colours.onSurface);
    });

    testWithHarness('and the row keeps clear of the gesture inset', (
      tester,
      harness,
    ) async {
      // The `BottomAppBar` this row replaced brought a `SafeArea` with it,
      // and that `SafeArea` is `B014`'s second criterion rather than
      // decoration: it is what holds the controls above the gesture bar
      // while the keyboard is down.
      const inset = 24.0;

      await showBar(tester, harness, gestureInset: inset);

      final strip = tester.getRect(find.byType(EditorBottomBar));
      final more = controlRect(tester, 'More');
      check(strip.bottom - more.bottom).isGreaterOrEqual(inset);
    });
  });

  testWithHarness('the markup button asks the screen for the markup strip', (
    tester,
    harness,
  ) async {
    var asked = 0;

    await showBar(tester, harness, onMarkup: () => asked++);
    await tester.tap(find.byTooltip('Formatting'));
    await tester.pumpAndSettle();

    check(asked).equals(1);
  });

  testWithHarness(
    'and is disabled, not hidden, on a note that may not be written',
    (tester, harness) async {
      // Unlike undo and redo, which come and go with the history: formatting
      // is offered on every note, so a greyed control is how the bar says
      // "here, but not on this one".
      await showBar(tester, harness, readOnly: true);

      final markup = tester.widget<IconButton>(
        find.ancestor(
          of: find.byIcon(Icons.text_format),
          matching: find.byType(IconButton),
        ),
      );
      check(markup.onPressed).isNull();
    },
  );

  testWithHarness('and again while the note\'s caret is not in its body', (
    tester,
    harness,
  ) async {
    // A third reason beside read-only and the trash: formatting acts on the
    // body's selection, so the button is greyed while the caret is in the
    // title or nowhere at all. It keeps its place in the row either way.
    await showBar(tester, harness, canFormat: false);

    final markup = tester.widget<IconButton>(
      find.ancestor(
        of: find.byIcon(Icons.text_format),
        matching: find.byType(IconButton),
      ),
    );
    check(markup.onPressed).isNull();
    check(find.byIcon(Icons.text_format).evaluate()).isNotEmpty();
  });

  testWithHarness('a note with no history yet offers neither undo nor redo', (
    tester,
    harness,
  ) async {
    await showBar(tester, harness);

    check(find.byIcon(Icons.undo).evaluate()).isEmpty();
    check(find.byIcon(Icons.redo).evaluate()).isEmpty();
    check(find.byIcon(Icons.add_box_outlined).evaluate()).isNotEmpty();
  });

  testWithHarness(
    'redo appears with undo, and waits disabled until it is used',
    (tester, harness) async {
      // Redo only ever becomes possible directly after an undo, so appearing
      // on its own would move the rest of the bar sideways every time.
      await showBar(tester, harness, canUndo: true);

      final redo = tester.widget<IconButton>(
        find.ancestor(
          of: find.byIcon(Icons.redo),
          matching: find.byType(IconButton),
        ),
      );
      check(redo.onPressed).isNull();
    },
  );

  testWithHarness('undo and redo call back to the session that owns them', (
    tester,
    harness,
  ) async {
    final calls = <String>[];

    await showBar(
      tester,
      harness,
      canUndo: true,
      canRedo: true,
      onUndo: () => calls.add('undo'),
      onRedo: () => calls.add('redo'),
    );
    await tester.tap(find.byIcon(Icons.undo));
    await tester.tap(find.byIcon(Icons.redo));
    await tester.pumpAndSettle();

    check(calls).deepEquals(['undo', 'redo']);
  });

  testWithHarness('a note this device may not write offers no undo or redo', (
    tester,
    harness,
  ) async {
    // Undoing writes the document back, so it belongs to the same refusal as
    // the title, the body and the labels.
    await showBar(
      tester,
      harness,
      canUndo: true,
      canRedo: true,
      readOnly: true,
    );

    check(find.byIcon(Icons.undo).evaluate()).isEmpty();
    check(find.byIcon(Icons.redo).evaluate()).isEmpty();
  });

  testWithHarness('the add button offers five things to put in a note', (
    tester,
    harness,
  ) async {
    await showBar(tester, harness);
    await tester.tap(find.byTooltip('Add'));
    await tester.pumpAndSettle();

    check(entriesOf(tester)).deepEquals([
      'Take photo',
      'Add image',
      'Drawing',
      'Recording',
      'Checkboxes',
    ]);
  });

  testWithHarness('and reports whichever one of them was chosen', (
    tester,
    harness,
  ) async {
    // The bar carries out none of them. Two are still placeholders, two put
    // a picture on the note and the fifth turns its checkbox mode on, and
    // only the screen holding the session can tell those apart.
    final chosen = <NoteAddition>[];

    await showBar(tester, harness, onAddition: chosen.add);
    for (final addition in NoteAddition.values) {
      await tester.tap(find.byTooltip('Add'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(addition.label));
      await tester.pumpAndSettle();
    }

    check(chosen).deepEquals(NoteAddition.values);
    check(find.text('This is not built yet.').evaluate()).isEmpty();
  });

  testWithHarness('an entry with nothing left to do is left out of the sheet', (
    tester,
    harness,
  ) async {
    // Absent, not greyed: a note that already shows its checkboxes has
    // nothing for that entry to turn on, which is a different statement from
    // a note refusing to be written -- and the same rule leaves Take photo
    // out where the platform has no camera.
    await showBar(
      tester,
      harness,
      omittedAdditions: const {NoteAddition.checkboxes},
    );
    await tester.tap(find.byTooltip('Add'));
    await tester.pumpAndSettle();

    check(
      entriesOf(tester),
    ).deepEquals(['Take photo', 'Add image', 'Drawing', 'Recording']);
  });

  testWithHarness('and the three that write are greyed on a read-only note', (
    tester,
    harness,
  ) async {
    // Each of the three writes: checkboxes is a transaction on the document
    // and a picture is a reference on the record, so offering any of them on
    // a note this device may not write would make read-only a lie. The two
    // remaining placeholders write nothing, so they stay offered.
    final chosen = <NoteAddition>[];

    await showBar(tester, harness, readOnly: true, onAddition: chosen.add);
    await tester.tap(find.byTooltip('Add'));
    await tester.pumpAndSettle();
    for (final greyed in const [
      NoteAddition.checkboxes,
      NoteAddition.takePhoto,
      NoteAddition.addImage,
    ]) {
      await tester.tap(find.text(greyed.label));
      await tester.pumpAndSettle();
    }

    check(chosen).isEmpty();
    await tester.tap(find.text('Drawing'));
    await tester.pumpAndSettle();
    check(chosen).deepEquals([NoteAddition.drawing]);
  });

  testWithHarness('the colour button opens the palette', (
    tester,
    harness,
  ) async {
    await showBar(tester, harness);
    await tester.tap(find.byTooltip('Colour'));
    await tester.pumpAndSettle();

    check(find.text('Colour').evaluate()).isNotEmpty();
    // Default and Keep's eleven, each named so the choice is not carried by
    // colour alone.
    check(find.byTooltip('Default').evaluate()).isNotEmpty();
    for (final swatch in NotePalette.swatches) {
      check(
        find.byTooltip(swatch.name).evaluate(),
        because: swatch.name,
      ).isNotEmpty();
    }
  });

  testWithHarness('and a tap reports the swatch and leaves the sheet up', (
    tester,
    harness,
  ) async {
    // Choosing a colour is a comparison, so the sheet applies as it goes
    // rather than popping with an answer.
    final chosen = <String?>[];
    await showBar(tester, harness, onColourChosen: chosen.add);
    await tester.tap(find.byTooltip('Colour'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Coral'));
    await tester.pumpAndSettle();

    check(chosen).deepEquals([NotePalette.swatches.first.value]);
    check(find.byTooltip('Coral').evaluate()).isNotEmpty();
  });

  testWithHarness('and Default reports no colour at all', (
    tester,
    harness,
  ) async {
    final chosen = <String?>[];
    await showBar(
      tester,
      harness,
      colour: NotePalette.swatches.first.value,
      onColourChosen: chosen.add,
    );
    await tester.tap(find.byTooltip('Colour'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Default'));
    await tester.pumpAndSettle();

    check(chosen).deepEquals([null]);
  });

  testWithHarness('and the note\'s own colour is the one ticked', (
    tester,
    harness,
  ) async {
    // Matched however the value was spelled: a note imported with a
    // lower-case hex is wearing that swatch, and a sheet that ticked nothing
    // would invite the user to "fix" a colour that is already right.
    final sand = NotePalette.swatches[2];
    await showBar(tester, harness, colour: sand.value.toLowerCase());
    await tester.tap(find.byTooltip('Colour'));
    await tester.pumpAndSettle();

    final ticked = find.descendant(
      of: find.byTooltip(sand.name),
      matching: find.byIcon(Icons.check),
    );
    check(ticked.evaluate()).isNotEmpty();
    check(find.byIcon(Icons.check).evaluate()).length.equals(1);
  });

  testWithHarness('the more button offers five actions on the note', (
    tester,
    harness,
  ) async {
    await showBar(tester, harness);
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();

    check(
      entriesOf(tester),
    ).deepEquals(['Search in note', 'Delete', 'Copy', 'Send', 'Labels']);
  });

  testWithHarness('and is titled with when the note was last edited', (
    tester,
    harness,
  ) async {
    final threeHoursAgo = DateTime.now().subtract(const Duration(hours: 3));

    await showBar(tester, harness, lastEditedAt: threeHoursAgo);
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();

    check(find.text('Edited 3 hours ago').evaluate()).isNotEmpty();
  });

  testWithHarness('the three actions that are not built say so', (
    tester,
    harness,
  ) async {
    await showBar(tester, harness);

    final unbuilt = NoteAction.values.where(
      (action) => action != NoteAction.labels && action != NoteAction.delete,
    );
    for (final action in unbuilt) {
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(action.label));
      await tester.pumpAndSettle();

      check(
        find
            .descendant(
              of: find.byType(AlertDialog),
              matching: find.text(action.label),
            )
            .evaluate(),
      ).isNotEmpty();
      check(find.text('This is not built yet.').evaluate()).isNotEmpty();

      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
    }
  });

  testWithHarness('delete calls back to the screen that owns the note', (
    tester,
    harness,
  ) async {
    // The bar reports the choice and does none of it: trashing needs a
    // service, a route to pop and a messenger, none of which it has.
    var asked = 0;

    await showBar(tester, harness, onDelete: () => asked++);
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();

    check(asked).equals(1);
    check(find.text('This is not built yet.').evaluate()).isEmpty();
  });

  testWithHarness('labels leads to the labels screen', (tester, harness) async {
    final note = await harness.noteService.createNote();

    await showBar(tester, harness, noteId: note.id);
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Labels'));
    await tester.pumpAndSettle();

    check(find.byType(LabelsScreen).evaluate()).isNotEmpty();
  });

  testWithHarness(
    'and both writing entries refuse a note that may not be written',
    (tester, harness) async {
      // Trashing queues the same snapshot a pin does, so offering it on a
      // frozen note would put a row behind the gate and make read-only a lie
      // (`doc/adr/0024-unapplicable-records-are-quarantined.md`).
      final note = await harness.noteService.createNote();
      var deleted = 0;

      await showBar(
        tester,
        harness,
        noteId: note.id,
        readOnly: true,
        onDelete: () => deleted++,
      );
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Labels'));
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();

      check(find.byType(LabelsScreen).evaluate()).isEmpty();
      check(deleted).equals(0);
      // The other three are placeholders whatever the note's state, so they
      // stay offered rather than being greyed out with it.
      await tester.tap(find.text('Copy'));
      await tester.pumpAndSettle();
      check(find.text('This is not built yet.').evaluate()).isNotEmpty();

      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
    },
  );
}
