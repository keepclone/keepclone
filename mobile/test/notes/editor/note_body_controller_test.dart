import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/notes/editor/input/note_text.dart';
import 'package:keepclone/notes/editor/note_body_controller.dart';

void main() {
  group('the region the keyboard is composing is drawn underlined', () {
    testWidgets('inside one run: the composed characters, and no others', (
      tester,
    ) async {
      final context = await _context(tester);
      final controller = _showing('oat milk', [_run(8)], _region(4, 8));

      final drawn = _drawn(controller, context, withComposing: true);

      final plain = styleForRun(context, null, _run(8))!;
      check(drawn).deepEquals([
        ('oat ', plain),
        ('milk', plain.copyWith(decoration: TextDecoration.underline)),
      ]);
    });

    testWidgets('across two runs: its part of each, each keeping its marks', (
      tester,
    ) async {
      final context = await _context(tester);
      final runs = [_run(4, bold: true), _run(4, italic: true)];
      final controller = _showing('oat milk', runs, _region(2, 6));

      final drawn = _drawn(controller, context, withComposing: true);

      final bold = styleForRun(context, null, runs[0])!;
      final italic = styleForRun(context, null, runs[1])!;
      check(drawn).deepEquals([
        ('oa', bold),
        ('t ', bold.copyWith(decoration: TextDecoration.underline)),
        ('mi', italic.copyWith(decoration: TextDecoration.underline)),
        ('lk', italic),
      ]);
    });

    testWidgets('over a heading: the heading\'s size stays', (tester) async {
      final context = await _context(tester);
      final heading = _run(3, heading: Heading.one);
      final controller = _showing('Oat', [heading], _region(0, 3));

      final drawn = _drawn(controller, context, withComposing: true);

      final style = styleForRun(context, null, heading)!;
      check(drawn).deepEquals([
        ('Oat', style.copyWith(decoration: TextDecoration.underline)),
      ]);
      check(
        drawn.single.$2.fontSize,
      ).equals(Theme.of(context).textTheme.headlineSmall!.fontSize);
    });

    testWidgets('over a struck-through base: the strike stays under it', (
      tester,
    ) async {
      final context = await _context(tester);
      const struck = TextStyle(decoration: TextDecoration.lineThrough);
      final controller = _showing('bread', [_run(5)], _region(2, 5));

      final drawn = _drawn(
        controller,
        context,
        withComposing: true,
        style: struck,
      );

      check(drawn.map((piece) => piece.$2.decoration)).deepEquals([
        TextDecoration.lineThrough,
        TextDecoration.combine([
          TextDecoration.lineThrough,
          TextDecoration.underline,
        ]),
      ]);
    });

    testWidgets('over an underlined run: one underline, inside and out', (
      tester,
    ) async {
      final context = await _context(tester);
      final controller = _showing('oat milk', [
        _run(8, underline: true),
      ], _region(4, 8));

      final drawn = _drawn(controller, context, withComposing: true);

      check(
        drawn.map((piece) => piece.$2.decoration),
      ).every((decoration) => decoration.equals(TextDecoration.underline));
      check(drawn.map((piece) => piece.$1).join()).equals('oat milk');
    });

    testWidgets('around a character outside the basic plane: in whole '
        'characters', (tester) async {
      final context = await _context(tester);
      final runs = [_run(1), _run(1, italic: true), _run(1)];
      final controller = _showing('a😀b', runs, _region(1, 3));

      final drawn = _drawn(controller, context, withComposing: true);

      check(_underlined(drawn)).equals('😀');
      check(drawn.map((piece) => piece.$1).join()).equals('a😀b');
    });
  });

  group('runs a turn out of step with the text still draw the region', () {
    testWidgets('runs shorter than the text: the rest plain, the region '
        'underlined over it', (tester) async {
      final context = await _context(tester);
      final bold = _run(3, bold: true);
      final controller = _showing('oat milk', [bold], _region(4, 8));

      final drawn = _drawn(controller, context, withComposing: true);

      final boldStyle = styleForRun(context, null, bold)!;
      const plain = TextStyle();
      check(drawn).deepEquals([
        ('oat', boldStyle),
        (' ', plain),
        ('milk', plain.copyWith(decoration: TextDecoration.underline)),
      ]);
    });

    testWidgets('runs longer than the text: clipped, the region underlined', (
      tester,
    ) async {
      final context = await _context(tester);
      final bold = _run(20, bold: true);
      final controller = _showing('oat', [bold], _region(0, 3));

      final drawn = _drawn(controller, context, withComposing: true);

      check(drawn).deepEquals([
        (
          'oat',
          styleForRun(
            context,
            null,
            bold,
          )!.copyWith(decoration: TextDecoration.underline),
        ),
      ]);
    });
  });

  // A region past the text's end, or reversed, is not among the cases:
  // `TextEditingController.value`'s setter asserts it away, so no debug
  // build can hold one to draw.
  group('nothing is drawn differently when there is no region to draw', () {
    final cases = {
      'the field does not ask for it': (_region(4, 8), false),
      'the region is empty': (_region(-1, -1), true),
      'the region is collapsed': (_region(4, 4), true),
    };
    for (final MapEntry(key: name, value: (region, asks)) in cases.entries) {
      testWidgets(name, (tester) async {
        final context = await _context(tester);
        final controller = _showing('oat milk', [_run(8)], region);

        final drawn = _drawn(controller, context, withComposing: asks);

        check(
          drawn,
        ).deepEquals([('oat milk', styleForRun(context, null, _run(8))!)]);
      });
    }

    // The editor's lock clears the region of a note in the trash, so a
    // read-only field holding one is met here, on a bare field.
    testWidgets('a read-only field, focused and holding a region', (
      tester,
    ) async {
      final controller = _showing('oat milk', [_run(8)], _region(4, 8));
      await tester.pumpWidget(
        MaterialApp(
          home: Material(
            child: TextField(
              controller: controller,
              readOnly: true,
              autofocus: true,
            ),
          ),
        ),
      );
      await tester.pump();

      final field = tester.state<EditableTextState>(find.byType(EditableText));
      final span = field.buildTextSpan();

      check(field.widget.focusNode.hasFocus).isTrue();
      check(controller.value.composing).equals(_region(4, 8));
      check(
        span.children!.cast<TextSpan>().map((child) => child.text),
      ).deepEquals(['oat milk']);
    });
  });
}

/// A composing region, spelt as the platform reports one: `-1, -1` is
/// none.
TextRange _region(int start, int end) => TextRange(start: start, end: end);

/// A controller holding `text` with `region` composing and `runs`
/// painting it, as the platform and the core leave one.
NoteBodyController _showing(
  String text,
  List<StyledRun> runs,
  TextRange region,
) {
  final controller = NoteBodyController()
    ..value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
      composing: region,
    )
    ..showRuns(runs);
  addTearDown(controller.dispose);
  return controller;
}

StyledRun _run(
  int scalars, {
  bool bold = false,
  bool italic = false,
  bool underline = false,
  Heading heading = Heading.none,
}) => StyledRun(
  scalars: scalars,
  bold: bold,
  italic: italic,
  underline: underline,
  heading: heading,
);

/// A context under the app's `MaterialApp`, which `styleForRun` reads
/// its heading sizes from.
Future<BuildContext> _context(WidgetTester tester) async {
  late BuildContext captured;
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) {
          captured = context;
          return const SizedBox.shrink();
        },
      ),
    ),
  );
  return captured;
}

/// The field's pieces as drawn: each child's text and its own style.
List<(String, TextStyle)> _drawn(
  NoteBodyController controller,
  BuildContext context, {
  required bool withComposing,
  TextStyle? style,
}) {
  final span = controller.buildTextSpan(
    context: context,
    style: style,
    withComposing: withComposing,
  );
  return [
    for (final child in span.children!.cast<TextSpan>())
      (child.text!, child.style ?? const TextStyle()),
  ];
}

String _underlined(List<(String, TextStyle)> drawn) => [
  for (final (text, style) in drawn)
    if (style.decoration?.contains(TextDecoration.underline) ?? false) text,
].join();
