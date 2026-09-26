import 'dart:typed_data';

import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart' hide Card;
import 'package:keepclone/notes/editor/note_editor_screen.dart';
import 'package:keepclone/notes/editor/note_title_field.dart';
import 'package:keepclone/notes/pictures/attachment_grid.dart';
import 'package:keepclone/notes/pictures/attachment_tile.dart';
import 'package:keepclone/notes/pictures/attachment_viewer.dart';
import 'package:keepclone/notes/pictures/picking/picked_picture.dart';
import 'package:keepclone/notes/pictures/picking/picture_picker.dart';
import 'package:keepclone/sync/sync_presence.dart';
import 'package:logging/logging.dart';

import '../../support/fake_core_client.dart';
import '../../sync/status_fixture.dart';
import 'note_fixture.dart';

const _noteId = 'note-1';

PickedPicture _picked(int width, int height) => PickedPicture(
  bytes: Uint8List.fromList([width, height]),
  width: width,
  height: height,
  mime: 'image/jpeg',
);

/// The device's gallery and camera, as a test writes them.
final class _Picker implements PicturePicker {
  _Picker({
    this.gallery = const [],
    this.photo,
    this.declines = false,
    this.breaks,
  });

  final List<Picked> gallery;
  final Picked? photo;
  final bool declines;

  /// What the gallery throws, for a device that fails to open it.
  final Object? breaks;

  @override
  Future<List<Picked>> pickFromGallery() async {
    if (declines) throw const PickingDeclined();
    if (breaks case final thrown?) throw thrown;
    return gallery;
  }

  @override
  Future<Picked?> takePhoto() async {
    if (declines) throw const PickingDeclined();
    return photo;
  }
}

/// One note with pictures, as the core keeps it: an attach puts one on
/// under a hash of its own, a remove takes it off.
final class _Note {
  _Note({
    this.body = 'milk',
    List<CardAttachment> pictures = const [],
    this.trashedAt,
    this.accountState = AccountState.ok,
  }) : pictures = [...pictures] {
    client = FakeCoreClient(answering: _answer);
  }

  late final FakeCoreClient client;
  String body;
  List<CardAttachment> pictures;
  int? trashedAt;
  AccountState accountState;

  /// What the next `AttachPicture` is refused with, once.
  Failure? refusesAttach;

  /// What a `RemoveAttachment` throws instead of answering.
  Object? removeThrows;

  int get reads => client.commands.whereType<Command_Note>().length;

  List<Operation> get operations => [
    for (final edit in client.commands.whereType<Command_Edit>())
      edit.operation,
  ];

  /// Whether a session holds the note. The core answers no read of a
  /// note no session holds, and neither does this.
  var _held = false;

  Reply _answer(Command command) => switch (command) {
    Command_OpenNote() => _holding(true),
    Command_CloseNote() => _holding(false),
    Command_Note() when !_held => const Reply.refused(
      failure: Failure.noteNotOpen(noteId: _noteId),
    ),
    Command_Note() => Reply.noteRead(
      note: noteSaying(body, attachments: pictures, trashedAt: trashedAt),
    ),
    Command_Edit(:final operation) => _edit(operation),
    Command_HoldCaret() => const Reply.caretHeld(anchorId: 1),
    Command_ResolveCaret() => const Reply.refused(
      failure: Failure.noSuchAnchor(anchorId: 1),
    ),
    Command_AttachmentBytes(:final hash) => Reply.refused(
      failure: Failure.blobNotYetStored(hash: hash),
    ),
    Command_Status() => Reply.status(
      status: aStatus(accountState: accountState),
    ),
    _ => const Reply.done(),
  };

  Reply _holding(bool held) {
    _held = held;
    return const Reply.done();
  }

  Reply _edit(Operation operation) {
    switch (operation) {
      case Operation_AttachPicture(:final width, :final height):
        final refused = refusesAttach;
        if (refused != null) {
          refusesAttach = null;
          return Reply.refused(failure: refused);
        }
        pictures = [
          ...pictures,
          pictureOf(
            'picked-${pictures.length}',
            width: width,
            height: height,
            delivery: Delivery.owed,
          ),
        ];
      case Operation_RemoveAttachment(:final hash):
        if (removeThrows case final thrown?) throw thrown;
        pictures = [
          for (final each in pictures)
            if (each.hash != hash) each,
        ];
      default:
        break;
    }
    return const Reply.edited(
      changed: true,
      automatic: false,
      canUndo: true,
      canRedo: false,
    );
  }
}

Future<void> _pump(
  WidgetTester tester,
  _Note note, {
  PicturePicker? picker,
  SyncPresence? presence,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: NoteEditorScreen(
        core: note.client,
        noteId: _noteId,
        picker: picker ?? _Picker(),
        presence: presence,
      ),
    ),
  );
  await tester.pumpAndSettle();
  addTearDown(note.client.close);
  addTearDown(imageCache.clear);
}

/// The editor as the notes list opens it for a note it has just made:
/// pushed over a host, so backing out pops to something.
Future<void> _pumpMade(
  WidgetTester tester,
  _Note note, {
  PicturePicker? picker,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => FilledButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => NoteEditorScreen(
                  core: note.client,
                  noteId: _noteId,
                  picker: picker ?? _Picker(),
                  justCreated: true,
                ),
              ),
            ),
            child: const Text('make a note'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('make a note'));
  await tester.pumpAndSettle();
  addTearDown(note.client.close);
  addTearDown(imageCache.clear);
}

Future<void> _backOut(WidgetTester tester) async {
  await tester.pageBack();
  await tester.pumpAndSettle();
}

int _trashes(_Note note) =>
    note.client.commands.whereType<Command_Trash>().length;

Future<void> _add(WidgetTester tester, String row) async {
  await tester.tap(find.bySemanticsLabel('Add'));
  await tester.pumpAndSettle();
  await tester.tap(find.text(row));
  await tester.pumpAndSettle();
}

void main() {
  group('bringing a picture in', () {
    testWidgets('Add image puts each picture on the note with what was '
        'measured', (tester) async {
      final note = _Note();
      await _pump(
        tester,
        note,
        picker: _Picker(gallery: [_picked(40, 30), _picked(30, 40)]),
      );

      await _add(tester, 'Add image');

      check(
        note.operations.whereType<Operation_AttachPicture>().map(
          (operation) => (operation.width, operation.height, operation.mime),
        ),
      ).deepEquals([(40, 30, 'image/jpeg'), (30, 40, 'image/jpeg')]);
      expect(find.byType(AttachmentTile), findsNWidgets(2));
    });

    testWidgets('Take photo puts the photograph on the note', (tester) async {
      final note = _Note();
      await _pump(tester, note, picker: _Picker(photo: _picked(40, 30)));

      await _add(tester, 'Take photo');

      check(
        note.operations.whereType<Operation_AttachPicture>(),
      ).length.equals(1);
      expect(find.byType(AttachmentTile), findsOneWidget);
    });

    testWidgets('a camera the device refuses says so', (tester) async {
      await _pump(tester, _Note(), picker: _Picker(declines: true));

      await _add(tester, 'Take photo');

      expect(find.text('Camera access was declined.'), findsOneWidget);
    });

    testWidgets('a picture the decoder cannot read is refused without '
        'asking the core', (tester) async {
      final note = _Note();
      await _pump(
        tester,
        note,
        picker: _Picker(gallery: const [UnreadablePicture()]),
      );

      await _add(tester, 'Add image');

      check(note.operations.whereType<Operation_AttachPicture>()).isEmpty();
      expect(
        find.text('That picture is in a format this app cannot show.'),
        findsOneWidget,
      );
    });

    testWidgets('a picture over the byte cap is said, and the note is not '
        'read again for it', (tester) async {
      final note = _Note()
        ..refusesAttach = const Failure.pictureTooLarge(
          sizeBytes: 20000000,
          limitBytes: 10000000,
        );
      await _pump(tester, note, picker: _Picker(gallery: [_picked(40, 30)]));
      final readsBefore = note.reads;

      await _add(tester, 'Add image');

      expect(find.text('That picture is too large to attach.'), findsOneWidget);
      check(note.reads).equals(readsBefore);
    });

    testWidgets('a session refusal while attaching reads the note again', (
      tester,
    ) async {
      final note = _Note()
        ..refusesAttach = const Failure.noteNotOpen(noteId: _noteId);
      await _pump(tester, note, picker: _Picker(gallery: [_picked(40, 30)]));
      final readsBefore = note.reads;

      await _add(tester, 'Add image');

      expect(find.text('That picture could not be attached.'), findsOneWidget);
      check(note.reads).isGreaterThan(readsBefore);
    });

    testWidgets('a picture over the pixel cap is said as too large', (
      tester,
    ) async {
      final note = _Note()
        ..refusesAttach = const Failure.pictureTooManyPixels(
          pixels: 100000000,
          limitPixels: 67108864,
        );
      await _pump(tester, note, picker: _Picker(gallery: [_picked(40, 30)]));

      await _add(tester, 'Add image');

      expect(find.text('That picture is too large to attach.'), findsOneWidget);
    });
  });

  group('the collage', () {
    testWidgets('it sits above the title, edge to edge', (tester) async {
      await _pump(tester, _Note(pictures: [pictureOf('p1')]));

      final grid = tester.getRect(find.byType(AttachmentGrid));
      final title = tester.getRect(find.byType(NoteTitleField));
      check(grid.left).equals(0);
      check(
        grid.width,
      ).equals(tester.view.physicalSize.width / tester.view.devicePixelRatio);
      check(title.top).isGreaterOrEqual(grid.bottom);
      check(title.left).equals(16);
    });

    testWidgets('a tap opens the viewer, whose Delete takes the picture '
        'off the note', (tester) async {
      final note = _Note(pictures: [pictureOf('p1'), pictureOf('p2')]);
      await _pump(tester, note);

      await tester.tap(find.byType(AttachmentTile).first);
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Delete this image'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();

      check(
        note.operations.whereType<Operation_RemoveAttachment>().map(
          (operation) => operation.hash,
        ),
      ).deepEquals(['p2']);
      expect(find.text('Image'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(AttachmentTile), findsOneWidget);
    });

    testWidgets('a trashed note opens a picture to look at, and offers no '
        'Delete', (tester) async {
      await _pump(tester, _Note(pictures: [pictureOf('p1')], trashedAt: 1));

      await tester.tap(find.byType(AttachmentTile));
      await tester.pumpAndSettle();

      expect(find.byType(AttachmentViewer), findsOneWidget);
      expect(find.bySemanticsLabel('Delete this image'), findsNothing);
      expect(find.text('Notes in Trash cannot be edited.'), findsNothing);
    });
  });

  group('the mark in an open note', () {
    testWidgets('an owed picture on a full account says it waits for space, '
        'from the presence handed in', (tester) async {
      final note = _Note(
        pictures: [pictureOf('p1', delivery: Delivery.owed)],
        accountState: AccountState.full,
      );
      final presence = SyncPresence(core: note.client, passNow: () async {});
      await presence.readStatus();

      await _pump(tester, note, presence: presence);

      expect(
        find.bySemanticsLabel('Not uploaded yet, waiting for space'),
        findsOneWidget,
      );
    });

    testWidgets('a delivery that moves while the keyboard holds a word open '
        'redraws the mark and writes no field', (tester) async {
      final note = _Note(
        body: 'Wond',
        pictures: [pictureOf('p1', delivery: Delivery.owed)],
      );
      await _pump(tester, note);
      await tester.showKeyboard(find.byType(TextField).last);
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'Wond',
          selection: TextSelection.collapsed(offset: 4),
          composing: TextRange(start: 0, end: 4),
        ),
      );
      await tester.pump();
      tester.testTextInput.log.clear();
      expect(find.bySemanticsLabel('Not uploaded yet'), findsOneWidget);

      note.pictures = [pictureOf('p1')];
      note.client.raise(
        const CoreEvent.noteChanged(noteId: _noteId, origin: Origin.remote()),
      );
      await tester.pump();
      await tester.pump();

      expect(find.bySemanticsLabel('Not uploaded yet'), findsNothing);
      check(
        tester.testTextInput.log.where(
          (call) => call.method == 'TextInput.setEditingState',
        ),
      ).isEmpty();
      final field = tester.widget<TextField>(find.byType(TextField).last);
      check(
        field.controller!.value.composing,
      ).equals(const TextRange(start: 0, end: 4));
    });
  });

  group('backing out of a note this screen made', () {
    testWidgets('one given a picture and no words is kept, and says '
        'nothing', (tester) async {
      final note = _Note(body: '');
      await _pumpMade(
        tester,
        note,
        picker: _Picker(gallery: [_picked(40, 30)]),
      );
      await _add(tester, 'Add image');

      await _backOut(tester);

      check(_trashes(note)).equals(0);
      expect(find.text('Empty note discarded'), findsNothing);
      expect(find.byType(NoteEditorScreen), findsNothing);
    });

    testWidgets('one given nothing is discarded, and says so', (tester) async {
      final note = _Note(body: '');
      await _pumpMade(tester, note);

      await _backOut(tester);

      check(_trashes(note)).equals(1);
      expect(find.text('Empty note discarded'), findsOneWidget);
    });

    testWidgets('one whose only picture was deleted is discarded, and says '
        'so', (tester) async {
      final note = _Note(body: '');
      await _pumpMade(
        tester,
        note,
        picker: _Picker(gallery: [_picked(40, 30)]),
      );
      await _add(tester, 'Add image');
      await tester.tap(find.byType(AttachmentTile));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Delete this image'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(find.byType(AttachmentViewer), findsNothing);

      await _backOut(tester);

      check(note.pictures).isEmpty();
      check(_trashes(note)).equals(1);
      expect(find.text('Empty note discarded'), findsOneWidget);
    });

    testWidgets('one given only spaces and a newline is discarded, and says '
        'so', (tester) async {
      final note = _Note(body: '');
      await _pumpMade(tester, note);
      await tester.enterText(find.byType(TextField).last, '  \n ');
      await tester.pumpAndSettle();

      await _backOut(tester);

      check(_trashes(note)).equals(1);
      expect(find.text('Empty note discarded'), findsOneWidget);
      expect(find.byType(NoteEditorScreen), findsNothing);
    });

    testWidgets('one given spaces and a picture is kept, and says '
        'nothing', (tester) async {
      final note = _Note(body: '');
      await _pumpMade(
        tester,
        note,
        picker: _Picker(gallery: [_picked(40, 30)]),
      );
      await tester.enterText(find.byType(TextField).last, '  \n ');
      await tester.pumpAndSettle();
      await _add(tester, 'Add image');

      await _backOut(tester);

      check(_trashes(note)).equals(0);
      expect(find.text('Empty note discarded'), findsNothing);
      expect(find.byType(NoteEditorScreen), findsNothing);
    });
  });

  group('what goes to the log', () {
    List<LogRecord> recorded() {
      final records = <LogRecord>[];
      final listening = Logger.root.onRecord.listen(records.add);
      addTearDown(listening.cancel);
      return records;
    }

    testWidgets('a gallery that fails to open is logged as severe, with '
        'what it threw', (tester) async {
      final records = recorded();
      final thrown = StateError('no gallery');
      await _pump(tester, _Note(), picker: _Picker(breaks: thrown));

      await _add(tester, 'Add image');

      final record = records.single;
      check(record.loggerName).equals('NotePictures');
      check(record.level).equals(Level.SEVERE);
      check(record.message).equals('could not ask for a picture');
      check(record.error).identicalTo(thrown);
      check(record.stackTrace).isNotNull();
    });

    testWidgets('a delete that throws is logged as severe, with what it '
        'threw', (tester) async {
      final records = recorded();
      final thrown = StateError('closed');
      final note = _Note(pictures: [pictureOf('p1')])..removeThrows = thrown;
      await _pump(tester, note);

      await tester.tap(find.byType(AttachmentTile));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Delete this image'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();

      final record = records.single;
      check(record.loggerName).equals('NotePictures');
      check(record.level).equals(Level.SEVERE);
      check(record.message).equals('could not delete a picture');
      check(record.error).identicalTo(thrown);
      check(record.stackTrace).isNotNull();
    });
  });
}
