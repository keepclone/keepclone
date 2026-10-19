import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart' hide Card;
import 'package:keepclone/notes/colour/note_palette.dart';
import 'package:keepclone/notes/editor/drag/dragging_row.dart';
import 'package:keepclone/notes/editor/note_editor_screen.dart';
import 'package:keepclone/notes/editor/widgets/checked_section.dart';
import 'package:keepclone/notes/editor/widgets/checklist_menu.dart';
import 'package:keepclone/notes/editor/widgets/checklist_row.dart';
import 'package:keepclone/notes/editor/widgets/copy_notice_line.dart';
import 'package:keepclone/notes/pictures/attachment_tile.dart';

import '../../support/fake_core_client.dart';
import '../../support/theme_fixture.dart';
import 'note_fixture.dart';

const _noteId = 'note-1';

const _coral = '#FAAFA8';
const _sand = '#FFF8B8';
const _mint = '#E2F6D3';

/// The swatch whose control step is the closest to its icon's 4.5:1,
/// in dark.
const _fog = '#D4E4ED';

/// Every pill and circle the editor draws, Undo and Redo included.
const _controls = [
  'Pin',
  'Archive',
  'Add',
  'Colour',
  'Formatting',
  'Undo',
  'Redo',
  'More',
];

/// The alpha the SDK's greyed `IconButton` paints `onSurface` at: 38%,
/// rounded to a byte as `withOpacity` rounds it.
final _sdkGreyedAlpha = (255 * 0.38).round();

/// The open note wears its colour edge to edge, its controls take the
/// one step the palette allows over it, everything quiet on it draws
/// its text colour, and its Colour button changes it from inside the
/// editor (ADR-0033).
void main() {
  group('the screen wears the note', () {
    testWidgets("a coral note is coral's light value in light", (tester) async {
      await _pump(tester, _Note(colour: _coral));

      check(_ground(tester)).equals(_surface(_coral, Brightness.light));
    });

    testWidgets("a coral note is coral's dark value in dark", (tester) async {
      await _pump(tester, _Note(colour: _coral), brightness: Brightness.dark);

      check(_ground(tester)).equals(_surface(_coral, Brightness.dark));
    });

    testWidgets("a Default note is the scheme's surface in light", (
      tester,
    ) async {
      await _pump(tester, _Note());

      check(_ground(tester)).equals(_scheme(tester).surface);
    });

    testWidgets("a Default note is the scheme's surface, in dark too", (
      tester,
    ) async {
      await _pump(tester, _Note(), brightness: Brightness.dark);

      check(_ground(tester)).equals(_scheme(tester).surface);
    });

    testWidgets('the app bar paints nothing over a coloured note', (
      tester,
    ) async {
      await _pump(tester, _Note(colour: _coral));

      final bar = tester.widget<Material>(
        find
            .descendant(
              of: find.byType(AppBar),
              matching: find.byType(Material),
            )
            .first,
      );
      check(bar.color).isNotNull().has((c) => c.a, 'alpha').equals(0);
    });

    testWidgets('pills and circles on a coloured note wear the control step', (
      tester,
    ) async {
      await _pump(tester, _Note(colour: _coral), brightness: Brightness.dark);

      final control = _control(_coral, Brightness.dark);
      for (final name in ['Pin', 'Archive', 'Add', 'Colour', 'More']) {
        check(because: name, _fillOf(tester, name)).equals(control);
      }
    });

    testWidgets("on a Default note they keep the scheme's step", (
      tester,
    ) async {
      await _pump(tester, _Note());

      final step = _scheme(tester).surfaceContainerHighest;
      for (final name in ['Pin', 'Colour', 'More']) {
        check(because: name, _fillOf(tester, name)).equals(step);
      }
    });

    for (final (state, trashedAt) in [('live', null), ('trashed', 1)]) {
      testWidgets('a label chip on a coloured $state note paints no fill', (
        tester,
      ) async {
        await _pump(
          tester,
          _Note(colour: _coral, labels: const ['Work'], trashedAt: trashedAt),
        );

        check(_paintUnder(tester, 'Work')).isEmpty();
      });
    }
    testWidgets('a lifted checklist row is carried on the note', (
      tester,
    ) async {
      final note = _Note(colour: _sand, checklist: true);
      await _pump(tester, note);

      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(RowHandle).first),
      );
      await gesture.moveBy(const Offset(0, 30));
      await tester.pump();

      final surface = tester.widget<Material>(
        find
            .descendant(
              of: find.byType(RowInHand),
              matching: find.byType(Material),
            )
            .first,
      );
      check(surface.color).equals(_surface(_sand, Brightness.light));
      await gesture.up();
      await tester.pumpAndSettle();
    });
  });

  group('a picture not drawn yet stands on the note', () {
    for (final brightness in Brightness.values) {
      testWidgets('on a coloured note in ${brightness.name}, a waiting and '
          'a broken tile wear the control step', (tester) async {
        await _pump(
          tester,
          _Note(colour: _coral, attachments: _waitingAndBroken),
          brightness: brightness,
        );

        final control = _control(_coral, brightness);
        check(_tileFill(tester, _waiting)).equals(control);
        check(_tileFill(tester, _broken)).equals(control);
        check(_glyphColour(tester)).equals(_scheme(tester).onSurface);
      });

      testWidgets('on a Default note in ${brightness.name}, they keep the '
          "scheme's grey pair", (tester) async {
        await _pump(
          tester,
          _Note(attachments: _waitingAndBroken),
          brightness: brightness,
        );

        final scheme = _scheme(tester);
        check(
          _tileFill(tester, _waiting),
        ).equals(scheme.surfaceContainerHighest);
        check(
          _tileFill(tester, _broken),
        ).equals(scheme.surfaceContainerHighest);
        check(_glyphColour(tester)).equals(scheme.onSurfaceVariant);
      });
    }
  });

  group('a pill or a circle draws its icon in the ink of its surface', () {
    for (final brightness in Brightness.values) {
      testWidgets('on a coloured note in ${brightness.name}, every enabled '
          'one draws onSurface', (tester) async {
        await _pumpEveryControlEnabled(tester, _fog, brightness);

        final ink = _scheme(tester).onSurface;
        for (final name in _controls) {
          check(because: name, _button(tester, name).onPressed).isNotNull();
          check(because: name, _inkOf(tester, name)).equals(ink);
        }
      });

      testWidgets('on a Default note in ${brightness.name}, every enabled '
          "one keeps the SDK's onSurfaceVariant", (tester) async {
        await _pumpEveryControlEnabled(tester, null, brightness);

        final ink = _scheme(tester).onSurfaceVariant;
        for (final name in _controls) {
          check(because: name, _button(tester, name).onPressed).isNotNull();
          check(because: name, _inkOf(tester, name)).equals(ink);
        }
      });

      testWidgets('on a coloured note in ${brightness.name}, a greyed pill '
          "and a greyed circle keep the SDK's faded ink", (tester) async {
        await _pump(
          tester,
          _Note(colour: _fog, trashedAt: 1),
          brightness: brightness,
        );

        final faded = _scheme(tester).onSurface.withAlpha(_sdkGreyedAlpha);
        for (final name in ['Pin', 'Archive', 'Add', 'Colour', 'Formatting']) {
          check(because: name, _button(tester, name).onPressed).isNull();
          check(because: name, _inkOf(tester, name)).equals(faded);
        }
      });
    }
  });

  group("a quiet reader draws the note's text colour", () {
    for (final brightness in Brightness.values) {
      testWidgets('on a coloured note in ${brightness.name}, every quiet '
          'reader on a checklist draws onSurface, and a ticked row draws '
          'it under its dim', (tester) async {
        await _pumpTickedChecklist(tester, _fog, brightness);

        final ink = _scheme(tester).onSurface;
        for (final MapEntry(key: name, value: glyph)
            in _quietReaders().entries) {
          check(because: name, _painted(tester, glyph)).equals((ink, 1));
        }
        for (final MapEntry(key: name, value: glyph)
            in _tickedReaders().entries) {
          check(
            because: name,
            _painted(tester, glyph),
          ).equals((ink, ChecklistColumns.tickedOpacity));
        }
      });

      testWidgets('on a Default note in ${brightness.name}, every quiet '
          "reader keeps today's ink, and a ticked row its dim", (tester) async {
        await _pumpTickedChecklist(tester, null, brightness);

        final scheme = _scheme(tester);
        final menu = Theme.of(
          tester.element(find.byType(NoteEditorScreen)),
        ).iconTheme.color;
        for (final MapEntry(key: name, value: glyph)
            in _quietReaders().entries) {
          final today = name == 'menu' ? menu : scheme.onSurfaceVariant;
          check(because: name, _painted(tester, glyph)).equals((today, 1));
        }
        const dim = ChecklistColumns.tickedOpacity;
        check(
          _painted(tester, _tickedReaders()['ticked words']!),
        ).equals((scheme.onSurface, dim));
        check(
          _painted(tester, _tickedReaders()['ticked box']!),
        ).equals((scheme.onSurfaceVariant, dim));
      });

      for (final (kind, colour) in [('coloured', _fog), ('Default', null)]) {
        testWidgets('on a $kind note in ${brightness.name}, Clear title '
            'draws the ink the checklist does', (tester) async {
          final note = _Note(colour: colour, title: 'Groceries');
          await _pump(tester, note, brightness: brightness);
          await tester.tap(find.widgetWithText(TextField, 'Groceries'));
          await tester.pumpAndSettle();

          final scheme = _scheme(tester);
          final ink = colour == null
              ? scheme.onSurfaceVariant
              : scheme.onSurface;
          check(_painted(tester, _glyphOf('Clear title'))).equals((ink, 1));
        });

        testWidgets('on a $kind note in ${brightness.name}, the formatting '
            'strip draws its marks while off, and Close, in that ink', (
          tester,
        ) async {
          await _pumpEveryControlEnabled(tester, colour, brightness);
          await tester.tap(find.bySemanticsLabel('Formatting'));
          await tester.pumpAndSettle();

          final scheme = _scheme(tester);
          final ink = colour == null
              ? scheme.onSurfaceVariant
              : scheme.onSurface;
          for (final name in _stripControls) {
            check(
              because: name,
              _painted(tester, _glyphOf(name)),
            ).equals((ink, 1));
          }
        });
      }

      testWidgets('on a coloured note in ${brightness.name}, a greyed '
          "checklist menu keeps the SDK's faded ink", (tester) async {
        await _pump(
          tester,
          _Note(colour: _fog, checklist: true, trashedAt: 1),
          brightness: brightness,
        );

        final faded = _scheme(tester).onSurface.withAlpha(_sdkGreyedAlpha);
        check(
          _painted(tester, _glyphOf(ChecklistMenu.name)),
        ).equals((faded, 1));
      });
    }

    testWidgets('the row in the hand draws the ink of the row it lifted', (
      tester,
    ) async {
      await _pump(
        tester,
        _Note(colour: _fog, checklist: true),
        brightness: Brightness.dark,
      );

      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(RowHandle).first),
      );
      await gesture.moveBy(const Offset(0, 30));
      await tester.pump();

      final ink = _scheme(tester).onSurface;
      for (final (name, icon) in [
        ('handle', Icons.drag_indicator),
        ('box', Icons.check_box_outline_blank),
      ]) {
        final inHand = find.descendant(
          of: find.byType(RowInHand),
          matching: find.byIcon(icon),
        );
        check(because: name, _painted(tester, _glyph(inHand))).equals((ink, 1));
      }
      await gesture.up();
      await tester.pumpAndSettle();
    });
  });

  group('the Colour button', () {
    testWidgets("opens the palette with the note's colour ticked", (
      tester,
    ) async {
      await _pump(tester, _Note(colour: _coral));

      await _openColours(tester);

      check(_ticked(tester, 'Coral')).isTrue();
      check(_ticked(tester, 'Default')).isFalse();
    });

    testWidgets('a pick sends one SetColour for this note, and Default '
        'clears it', (tester) async {
      final note = _Note(colour: _coral);
      await _pump(tester, note);

      await _openColours(tester);
      await tester.tap(find.byTooltip('Sand'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Default'));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      check(note.colourCommands).deepEquals([
        const Command.setColour(noteId: _noteId, colour: _sand),
        const Command.setColour(noteId: _noteId),
      ]);
    });

    testWidgets('the sheet stays up while the note repaints behind it', (
      tester,
    ) async {
      await _pump(tester, _Note(colour: _coral));

      await _openColours(tester);
      await tester.tap(find.byTooltip('Sand'));
      await tester.pumpAndSettle();

      check(_ticked(tester, 'Sand')).isTrue();
      check(_ground(tester)).equals(_surface(_sand, Brightness.light));
    });

    testWidgets('the screen paints what the core read back, not the tap', (
      tester,
    ) async {
      final note = _Note(colour: _coral)..stores = (_) => _mint;
      await _pump(tester, note);

      await _openColours(tester);
      await tester.tap(find.byTooltip('Sand'));
      await tester.pumpAndSettle();

      check(_ground(tester)).equals(_surface(_mint, Brightness.light));
    });

    testWidgets('a trashed note offers no palette and sends nothing', (
      tester,
    ) async {
      final note = _Note(colour: _coral, trashedAt: 1);
      await _pump(tester, note);

      check(_button(tester, 'Colour').onPressed).isNull();
      await tester.tap(find.bySemanticsLabel('Colour'));
      await tester.pumpAndSettle();

      expect(find.byTooltip('Sand'), findsNothing);
      expect(find.text('Notes in Trash cannot be edited.'), findsOneWidget);
      check(note.colourCommands).isEmpty();
    });
  });

  testWidgets("another device's colour change repaints the open note", (
    tester,
  ) async {
    final note = _Note(colour: _coral);
    await _pump(tester, note);

    note.colour = _mint;
    note.client.raise(
      const CoreEvent.noteChanged(noteId: _noteId, origin: Origin.remote()),
    );
    await tester.pumpAndSettle();

    check(_ground(tester)).equals(_surface(_mint, Brightness.light));
  });
}

// -------------------------------------------------------------------

Future<void> _pump(
  WidgetTester tester,
  _Note note, {
  Brightness brightness = Brightness.light,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeFixture.of(brightness),
      home: NoteEditorScreen(core: note.client, noteId: _noteId),
    ),
  );
  await tester.pumpAndSettle();
  addTearDown(note.client.close);
}

/// The editor on a note of [colour] with every pill and circle enabled:
/// Undo and Redo both offered, and the caret in the body, which is what
/// Formatting acts on.
Future<void> _pumpEveryControlEnabled(
  WidgetTester tester,
  String? colour,
  Brightness brightness,
) async {
  final note = _Note(colour: colour, canUndo: true, canRedo: true);
  await _pump(tester, note, brightness: brightness);
  await tester.tap(find.byType(TextField).last);
  await tester.pumpAndSettle();
}

/// The editor on a checklist of [colour] with ticked rows, a greyed
/// parent, a kept copy's line, and the caret in `bread`, so its `X`
/// shows.
Future<void> _pumpTickedChecklist(
  WidgetTester tester,
  String? colour,
  Brightness brightness,
) async {
  await _pump(
    tester,
    _Note(colour: colour, checklist: true, ticked: true),
    brightness: brightness,
  );
  await tester.tap(find.widgetWithText(TextField, 'bread'));
  await tester.pumpAndSettle();
}

/// The kept copy's notice [_Note] reads with ticked rows.
const _notice = CopyNotice(cause: NoticeCause.horizon, noteId: 'other');

/// The formatting strip's controls that draw no fill: the marks, all
/// off, and Close.
const _stripControls = [
  'Bold',
  'Italic',
  'Underline',
  'Clear formatting',
  'Close formatting',
];

/// Every quiet reader on [_pumpTickedChecklist]'s checklist but the
/// ticked row, by what paints it.
Map<String, Finder> _quietReaders() {
  Finder inRow(String text, IconData icon) => _glyph(
    find.descendant(
      of: find.widgetWithText(ChecklistRowView, text),
      matching: find.byIcon(icon),
    ),
  );
  Finder inside(Type widget, IconData icon) => _glyph(
    find.descendant(of: find.byType(widget), matching: find.byIcon(icon)),
  );
  return {
    'box': inRow('milk', Icons.check_box_outline_blank),
    'handle': inRow('milk', Icons.drag_indicator),
    'X': inRow('bread', Icons.close),
    '+': inside(AddListItemRow, Icons.add),
    'List item': _glyph(find.text(AddListItemRow.label)),
    'arrow': inside(CheckedSectionHeader, Icons.expand_more),
    'heading': _glyph(find.text(checkedItemsLabel(2))),
    'menu': _glyphOf(ChecklistMenu.name),
    "kept copy's line": _glyph(find.text(copyNoticeLine(_notice.cause))),
  };
}

/// The ticked row `coffee`: its words and its box.
Map<String, Finder> _tickedReaders() => {
  'ticked words': find.descendant(
    of: find.widgetWithText(TextField, 'coffee'),
    matching: find.byType(EditableText),
  ),
  'ticked box': _glyph(
    find.descendant(
      of: find.widgetWithText(ChecklistRowView, 'coffee'),
      matching: find.byIcon(Icons.check_box),
    ),
  ),
};

/// The text that draws [widget]: the glyph an `Icon` or a `Text` paints.
Finder _glyph(Finder widget) =>
    find.descendant(of: widget, matching: find.byType(RichText));

/// The glyph of the button whose icon is named [name].
Finder _glyphOf(String name) => _glyph(
  find
      .ancestor(
        of: find.bySemanticsLabel(name),
        matching: find.byType(IconButton),
      )
      .first,
);

/// What [glyph] is painted in, and how much of it the dims above it
/// leave: the colour as drawn, whichever style, theme or argument set
/// it, and never a property the paint could ignore.
(Color?, double) _painted(WidgetTester tester, Finder glyph) {
  final ink = switch (tester.widget(glyph)) {
    EditableText(:final style) => style.color,
    RichText(:final text) => text.style?.color,
    final other => throw StateError('$other paints no text'),
  };
  final dims = tester.widgetList<Opacity>(
    find.ancestor(of: glyph, matching: find.byType(Opacity)),
  );
  return (ink, dims.fold(1.0, (left, dim) => left * dim.opacity));
}

Future<void> _openColours(WidgetTester tester) async {
  await tester.tap(find.bySemanticsLabel('Colour'));
  await tester.pumpAndSettle();
}

/// What a note storing [colour] paints in [brightness], as the core
/// answers it.
Color _surface(String colour, Brightness brightness) =>
    NotePalette.paintOf(ThemeFixture.stored(colour), brightness)!.surface;

/// The fill of a control on a note storing [colour] in [brightness].
Color _control(String colour, Brightness brightness) =>
    NotePalette.paintOf(ThemeFixture.stored(colour), brightness)!.control;

ColorScheme _scheme(WidgetTester tester) =>
    Theme.of(tester.element(find.byType(NoteEditorScreen))).colorScheme;

/// What the screen is painted on: the `Material` the editor's
/// `Scaffold` lays everything out in.
Color? _ground(WidgetTester tester) => tester
    .widget<Material>(
      find
          .descendant(
            of: find.byType(Scaffold).first,
            matching: find.byType(Material),
          )
          .first,
    )
    .color;

IconButton _button(WidgetTester tester, String name) =>
    tester.widget<IconButton>(
      find
          .ancestor(
            of: find.bySemanticsLabel(name),
            matching: find.byType(IconButton),
          )
          .first,
    );

Color? _fillOf(WidgetTester tester, String name) =>
    _button(tester, name).style?.backgroundColor?.resolve({});

/// The colour the icon on the button named [name] is painted in: what
/// its glyph is drawn with, whichever style, theme or argument set it.
Color? _inkOf(WidgetTester tester, String name) => tester
    .widget<RichText>(
      find.descendant(
        of: find
            .ancestor(
              of: find.bySemanticsLabel(name),
              matching: find.byType(IconButton),
            )
            .first,
        matching: find.byType(RichText),
      ),
    )
    .text
    .style
    ?.color;

/// Every colour the chip saying [label] paints behind its text.
Iterable<Color> _paintUnder(WidgetTester tester, String label) {
  final chip = find.ancestor(
    of: find.text(label),
    matching: find.byType(ActionChip),
  );
  final materials = find
      .descendant(of: chip, matching: find.byType(Material))
      .evaluate()
      .map(_paintOf);
  final inks = tester
      .widgetList<Ink>(find.descendant(of: chip, matching: find.byType(Ink)))
      .map((ink) => (ink.decoration as ShapeDecoration?)?.color)
      .whereType<Color>();
  return [...materials, ...inks].where((colour) => colour.a > 0);
}

/// What a `Material` paints: its colour, or on the canvas type with
/// none, the theme's `canvasColor` — which is how a chip paints a fill
/// no chip property reaches.
Color _paintOf(Element element) {
  final material = element.widget as Material;
  final canvas = material.type == MaterialType.canvas
      ? Theme.of(element).canvasColor
      : const Color(0x00000000);
  return material.color ?? canvas;
}

/// A picture the account does not hold yet, which waits.
const _waiting = 'waiting';

/// A picture whose bytes are not the ones it names, which is broken.
const _broken = 'broken';

const _waitingAndBroken = [
  CardAttachment(
    hash: _waiting,
    mime: 'image/png',
    isImage: true,
    width: 400,
    height: 300,
    delivery: Delivery.delivered,
  ),
  CardAttachment(
    hash: _broken,
    mime: 'image/png',
    isImage: true,
    width: 400,
    height: 300,
    delivery: Delivery.delivered,
  ),
];

/// The flat box the tile of [hash] draws while it has no picture.
Color _tileFill(WidgetTester tester, String hash) => tester
    .widget<ColoredBox>(
      find.descendant(
        of: find.byWidgetPredicate(
          (widget) =>
              widget is AttachmentTile && widget.attachment.hash == hash,
        ),
        matching: find.byType(ColoredBox),
      ),
    )
    .color;

Color? _glyphColour(WidgetTester tester) =>
    tester.widget<Icon>(find.byIcon(Icons.broken_image_outlined)).color;

bool _ticked(WidgetTester tester, String name) => find
    .descendant(of: find.byTooltip(name), matching: find.byIcon(Icons.check))
    .evaluate()
    .isNotEmpty;

/// The note the core answers with, and the colour it keeps.
final class _Note {
  _Note({
    this.colour,
    this.labels = const [],
    this.trashedAt,
    this.checklist = false,
    this.ticked = false,
    this.title = '',
    this.attachments = const [],
    this.canUndo = false,
    this.canRedo = false,
  }) {
    client = FakeCoreClient(answering: _answer);
  }

  /// The note's pictures, none of whose bytes are here: [_broken]'s
  /// are answered as not the ones named, every other's as not stored.
  final List<CardAttachment> attachments;

  late final FakeCoreClient client;

  /// The colour the next read answers with.
  String? colour;

  final List<String> labels;
  final int? trashedAt;

  /// Whether the note is read as a checklist of two rows.
  final bool checklist;

  /// Whether that checklist also has `coffee` ticked, `apples` ticked
  /// under `fruit` — which the checked section heads as a greyed parent
  /// — and a kept copy's notice.
  final bool ticked;

  /// The title a note that is not a checklist reads with.
  final String title;

  /// What the note has to undo and redo, as every read and edit says.
  final bool canUndo;
  final bool canRedo;

  /// What a `SetColour` leaves on the note; by default what was sent.
  String? Function(String? sent) stores = (sent) => sent;

  List<Command_SetColour> get colourCommands =>
      client.commands.whereType<Command_SetColour>().toList();

  Reply _answer(Command command) => switch (command) {
    Command_Note() => Reply.noteRead(note: _read()),
    Command_SetColour(colour: final sent) => _set(sent),
    Command_AttachmentBytes(:final hash) => Reply.refused(
      failure: hash == _broken
          ? Failure.blobAddressMismatch(expected: hash, actual: 'other')
          : Failure.blobNotYetStored(hash: hash),
    ),
    Command_Edit() => Reply.edited(
      changed: false,
      automatic: false,
      canUndo: canUndo,
      canRedo: canRedo,
    ),
    Command_HoldCaret(:final at) => _hold(at),
    Command_ResolveCaret(:final anchorId) => _resolve(anchorId),
    _ => const Reply.done(),
  };

  /// The newest caret hold's token and where it was taken. The core
  /// keeps one held caret per open note, so an older token is refused;
  /// no edit here moves the text, so the position stays where it was.
  int _holds = 0;
  int _heldAt = 0;

  Reply _hold(int at) {
    _holds += 1;
    _heldAt = at;
    return Reply.caretHeld(anchorId: _holds);
  }

  Reply _resolve(int anchorId) => anchorId == _holds
      ? Reply.caretAt(at: _heldAt)
      : Reply.refused(failure: Failure.noSuchAnchor(anchorId: anchorId));

  Note _read() => switch ((checklist, ticked)) {
    (true, false) => checklistOf(
      [lineSaying('milk'), lineSaying('bread')],
      unchecked: [rowOf(0), rowOf(1)],
      trashedAt: trashedAt,
      colour: ThemeFixture.stored(colour),
    ),
    (true, true) => noteOfLines(
      [
        lineSaying('milk'),
        lineSaying('bread'),
        lineSaying('fruit'),
        lineSaying('apples', checked: true, indented: true),
        lineSaying('coffee', checked: true),
      ],
      showsCheckboxes: true,
      uncheckedRows: [rowOf(0), rowOf(1), rowOf(2)],
      checkedRows: [rowOf(2, context: true), rowOf(3, parent: 2), rowOf(4)],
      copyNotice: _notice,
      colour: ThemeFixture.stored(colour),
    ),
    (false, _) => noteSaying(
      'milk',
      title: title,
      labels: labels,
      trashedAt: trashedAt,
      attachments: attachments,
      canUndo: canUndo,
      canRedo: canRedo,
      colour: ThemeFixture.stored(colour),
    ),
  };

  Reply _set(String? sent) {
    colour = stores(sent);
    return const Reply.done();
  }
}
