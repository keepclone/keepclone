import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/domain/note_preview.dart';

void main() {
  group('the stored form', () {
    test('carries every line, its heading and each of its runs', () {
      final preview = NotePreview.of(
        lines: const [
          PreviewLine(runs: [PreviewRun('Shopping')], headingLevel: 1),
          PreviewLine(
            runs: [
              PreviewRun('milk', bold: true),
              PreviewRun(', bread', italic: true),
              PreviewRun(' and coffee', underline: true),
            ],
          ),
        ],
      );

      final read = NotePreview.stored(preview.stored);

      check(read.lines).length.equals(2);
      check(read.lines.first.headingLevel).equals(1);
      check(read.lines.first.text).equals('Shopping');
      final runs = read.lines.last.runs;
      check(
        runs.map((run) => run.text),
      ).deepEquals(['milk', ', bread', ' and coffee']);
      check(runs[0].bold).isTrue();
      check(runs[1].italic).isTrue();
      check(runs[2].underline).isTrue();
    });

    test(
      'carries a checklist: what is nested, what is ticked, what was cut',
      () {
        final preview = NotePreview.of(
          lines: const [
            PreviewLine(runs: [PreviewRun('milk')]),
            PreviewLine(runs: [PreviewRun('the good one')], indented: true),
          ],
          showsCheckboxes: true,
          tickedCount: 3,
          truncated: true,
        );

        final read = NotePreview.stored(preview.stored);

        check(read.showsCheckboxes).isTrue();
        check(read.tickedCount).equals(3);
        check(read.truncated).isTrue();
        check(read.lines.first.indented).isFalse();
        check(read.lines.last.indented).isTrue();
      },
    );

    test('says nothing as the empty string, which is the column default', () {
      // A note nobody has opened has no document row at all, so the column
      // defaults to `''` and the value has to read it as a preview rather
      // than throw on it (`data/documents_table.dart`).
      check(NotePreview.of().stored).isEmpty();
      check(NotePreview.empty.stored).isEmpty();

      final read = NotePreview.stored('');

      check(read.lines).isEmpty();
      check(read.showsCheckboxes).isFalse();
      check(read.tickedCount).equals(0);
      check(read.truncated).isFalse();
      check(read.plainText).isEmpty();
    });

    test('refuses a value of some other shape rather than guessing', () {
      // There is no install worth migrating, and the standing answer to a
      // stored value this build cannot read is to clear the app data
      // (`database/app_database.dart`). Guessing would put a wrong card on
      // screen and never say so.
      check(() => NotePreview.stored('not a preview at all').lines).throws();
    });
  });

  group('two previews', () {
    test('are equal when their stored forms are, decoded or not', () {
      final one = NotePreview.of(
        lines: const [
          PreviewLine(runs: [PreviewRun('milk')]),
        ],
      );
      final other = NotePreview.stored(one.stored);

      check(one).equals(other);
      check(one.hashCode).equals(other.hashCode);

      // Reading the lines fills a cache, and a cache is not state anything
      // outside can see: the two are still the same value.
      check(other.lines).isNotEmpty();
      check(one).equals(other);
      check(one.hashCode).equals(other.hashCode);
    });

    test('differ when one says something the other does not', () {
      final plain = NotePreview.of(
        lines: const [
          PreviewLine(runs: [PreviewRun('milk')]),
        ],
      );
      final bold = NotePreview.of(
        lines: const [
          PreviewLine(runs: [PreviewRun('milk', bold: true)]),
        ],
      );

      check(plain).not((it) => it.equals(bold));
    });
  });

  test('the plain text is the lines, one per line', () {
    final preview = NotePreview.of(
      lines: const [
        PreviewLine(runs: [PreviewRun('milk')]),
        PreviewLine(runs: [PreviewRun('bread'), PreviewRun(' and coffee')]),
      ],
    );

    check(preview.plainText).equals('milk\nbread and coffee');
  });
}
