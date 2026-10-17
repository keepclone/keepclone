import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart' hide Card;
import 'package:keepclone/core/core_client.dart';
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
import '../pictures/picture_fixture.dart';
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
    this.holdsItsAnswer = false,
  });

  final List<Picked> gallery;
  final Picked? photo;
  final bool declines;

  /// What the gallery throws, for a device that fails to open it.
  final Object? breaks;

  /// Whether the gallery answers only once [answer] is called: the
  /// system picker has closed and `image_picker` is still resizing.
  final bool holdsItsAnswer;
  final _answered = Completer<void>();

  void answer() => _answered.complete();

  @override
  Future<List<Picked>> pickFromGallery() async {
    if (holdsItsAnswer) await _answered.future;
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
    this.notStored = false,
  }) : pictures = [...pictures] {
    client = _InOrder(FakeCoreClient(answering: _answer));
  }

  late final _InOrder client;
  String body;
  List<CardAttachment> pictures;
  int? trashedAt;
  AccountState accountState;

  /// Whether the status names this note as one whose pictures the
  /// server said it does not hold (RFC008).
  final bool notStored;

  /// What the next `AttachPicture` is refused with, once.
  Failure? refusesAttach;

  /// What every `AttachPicture` is refused with, from when it is set.
  Failure? refusesEveryAttach;

  /// What the `AttachPicture` of each number is refused with, counting
  /// from 1 in the order the core takes them.
  final refusesAttachNumbered = <int, Failure>{};
  var _attachesTaken = 0;

  /// Holds the next `AttachPicture` at its turn until the answer is
  /// completed; everything sent after it waits behind it.
  Completer<void> holdsTheNextAttach() => client.holdTheNextAttach();

  /// What a `RemoveAttachment` fails with instead of answering: the
  /// `CoreUnavailable` of a core whose actor has stopped, the one way
  /// the bridge fails a reply.
  CoreUnavailable? removeThrows;

  /// What every read of the note is refused with, from when it is set:
  /// a refusal no read cures, which locks the editor.
  Failure? refusesReads;

  /// What every `AttachPicture` throws instead of answering, from when
  /// it is set: `CoreUnavailable` for a core whose actor has stopped,
  /// as the bridge's typed calls meet it.
  CoreUnavailable? attachThrows;

  /// What every load of a picture's bytes is answered with, from when it
  /// is set: the picture has reached the server since the last ask.
  /// Until then every load is refused as not stored yet.
  Uint8List? bytesOnServer;

  int get reads => client.commands.whereType<Command_Note>().length;

  int get bytesAsked =>
      client.commands.whereType<Command_AttachmentBytes>().length;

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
    Command_Note() when refusesReads != null => Reply.refused(
      failure: refusesReads!,
    ),
    Command_Note() => Reply.noteRead(
      note: noteSaying(body, attachments: pictures, trashedAt: trashedAt),
    ),
    Command_Edit() when !_held => const Reply.refused(
      failure: Failure.noteNotOpen(noteId: _noteId),
    ),
    Command_Edit() when trashedAt != null => const Reply.refused(
      failure: Failure.noteInTrash(noteId: _noteId),
    ),
    Command_Edit(:final operation) => _edit(operation),
    Command_TrashWindow() => const Reply.trashWindow(days: 7),
    Command_Trash(:final noteId) ||
    Command_Restore(:final noteId) ||
    Command_DeleteForever(:final noteId) when noteId != _noteId =>
      Reply.refused(failure: Failure.noSuchNote(noteId: noteId)),
    Command_Trash() => _trashing(1),
    Command_Restore() => _trashing(null),
    Command_HoldCaret() => const Reply.caretHeld(anchorId: 1),
    Command_ResolveCaret() => const Reply.refused(
      failure: Failure.noSuchAnchor(anchorId: 1),
    ),
    Command_AttachmentBytes() when bytesOnServer != null => Reply.bytes(
      bytes: bytesOnServer!,
    ),
    Command_AttachmentBytes(:final hash) => Reply.refused(
      failure: Failure.blobNotYetStored(hash: hash),
    ),
    Command_Status() => Reply.status(status: _status()),
    _ => const Reply.done(),
  };

  Status _status() {
    final missing = notStored ? const [_noteId] : const <String>[];
    return aStatus(
      accountState: accountState,
      attachmentsNotOnDevice: notStored ? pictures.length : 0,
      notesWithPicturesNotOnDevice: missing,
      notesWithPicturesNotStored: missing,
    );
  }

  Reply _holding(bool held) {
    _held = held;
    return const Reply.done();
  }

  Reply _trashing(int? at) {
    trashedAt = at;
    return const Reply.done();
  }

  Reply _edit(Operation operation) {
    switch (operation) {
      case Operation_AttachPicture(:final width, :final height):
        if (attachThrows case final thrown?) throw thrown;
        _attachesTaken += 1;
        final refused =
            refusesAttach ??
            refusesAttachNumbered[_attachesTaken] ??
            refusesEveryAttach;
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

/// The shared fake behind the bridge's order: a command is handed on
/// only once the one before it has answered, as `BridgeCoreClient`
/// does, so the note answers each as it stands when that command's
/// turn comes and not when it was sent. Not the shared `WithholdingCore`:
/// that one hands each command on at once and holds only the answer.
final class _InOrder implements CoreClient {
  _InOrder(this._inner);

  final FakeCoreClient _inner;
  var _sent = 0;
  Future<void> _turn = Future.value();
  final _heldAttaches = Queue<Completer<void>>();
  Completer<void>? _heldTrash;

  /// Every command handed to the core, in the order it took them.
  List<Command> get commands => _inner.commands;

  void raise(CoreEvent event) => _inner.raise(event);

  Future<void> close() => _inner.close();

  Completer<void> holdTheNextAttach() {
    final held = Completer<void>();
    _heldAttaches.add(held);
    return held;
  }

  /// Holds the next `Trash` at its turn until the answer is completed.
  Completer<void> holdTheTrash() => _heldTrash = Completer<void>();

  @override
  Stream<CoreEvent> get events => _inner.events;

  @override
  int removedByReturn(String line) => _inner.removedByReturn(line);

  @override
  TitleInsertion titleInsertion(int titleLength, String text) =>
      _inner.titleInsertion(titleLength, text);

  @override
  Sent send(Command command) {
    final reply = _turn.then((_) => _handOn(command));
    // A picture's bytes go beside the order, as `BridgeCoreClient`
    // sends them: after the commands before them, and nothing waits for
    // their answer.
    if (command is Command_AttachmentBytes) {
      return Sent(++_sent, reply);
    }
    // A completer of its own, as in `BridgeCoreClient`: a handler on
    // `reply` would mark a failed answer handled.
    final answered = Completer<void>();
    _turn = answered.future;
    return Sent(++_sent, reply.whenComplete(answered.complete));
  }

  Future<Reply> _handOn(Command command) async {
    if (command case Command_Edit(
      operation: Operation_AttachPicture(),
    ) when _heldAttaches.isNotEmpty) {
      await _heldAttaches.removeFirst().future;
    }
    if (command is Command_Trash) {
      final held = _heldTrash;
      _heldTrash = null;
      await held?.future;
    }
    return _inner.send(command).reply;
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
}) => _pumpOver(tester, note, picker: picker, justCreated: true);

/// The editor pushed over a host whose screen says "make a note", so
/// backing out pops to something and a sentence has somewhere to land.
Future<void> _pumpOver(
  WidgetTester tester,
  _Note note, {
  PicturePicker? picker,
  bool justCreated = false,
  SyncPresence? presence,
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
                  justCreated: justCreated,
                  presence: presence,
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

/// The decoder runs off the test's fake clock: real time is given to it
/// until the frame is on screen.
Future<void> _untilDrawn(WidgetTester tester) async {
  for (var attempt = 0; attempt < 20; attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
    if (find.byType(RawImage).evaluate().isNotEmpty) return;
  }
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

/// Frames enough for a sheet, a route or a snackbar to finish moving:
/// the first frame after a start only stamps its animation's clock.
/// Not `pumpAndSettle`: the bar a pick shows animates for as long as
/// the pick is out, and would never settle.
Future<void> _frames(WidgetTester tester) async {
  await tester.pump();
  for (var frame = 0; frame < 3; frame++) {
    await tester.pump(const Duration(milliseconds: 300));
  }
}

/// Add image, with the pick left out for the test to answer.
Future<void> _startAddingImages(WidgetTester tester) async {
  await tester.tap(find.bySemanticsLabel('Add'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Add image'));
  await _frames(tester);
}

Future<void> _pressBack(WidgetTester tester) async {
  await tester.pageBack();
  await _frames(tester);
}

List<Command_Edit> _attaches(_Note note) => [
  for (final command in note.client.commands.whereType<Command_Edit>())
    if (command.operation is Operation_AttachPicture) command,
];

/// Whether `CloseNote` reached the core after the last attach did.
bool _closedAfterTheAttaches(_Note note) {
  final commands = note.client.commands;
  final close = commands.indexWhere((each) => each is Command_CloseNote);
  final lastAttach = commands.lastIndexWhere(
    (each) => each is Command_Edit && each.operation is Operation_AttachPicture,
  );
  return close > lastAttach;
}

List<LogRecord> _recorded() {
  final records = <LogRecord>[];
  final listening = Logger.root.onRecord.listen(records.add);
  addTearDown(listening.cancel);
  return records;
}

Iterable<LogRecord> _severe(List<LogRecord> records) =>
    records.where((record) => record.level >= Level.SEVERE);

const _tooLarge = Failure.pictureTooLarge(
  sizeBytes: 20000000,
  limitBytes: 10000000,
);

List<PickedPicture> get _three => [
  _picked(40, 30),
  _picked(30, 40),
  _picked(20, 20),
];

/// What the screen beneath says once the editor has trashed the note.
const _trashNotice = 'Note moved to trash';

/// Add image with the picker's answer held, the more sheet's Delete,
/// then the question's Delete pressed while the pick's first attach is
/// out and held at the core: the Trash meets an attach in flight and
/// the rest of the pick not yet sent. The question does not stop the
/// pick, so the picker answers while it is up.
Future<Completer<void>> _trashWhileAnAttachIsHeld(
  WidgetTester tester,
  _Note note,
  List<Picked> gallery, {
  bool typing = false,
}) async {
  final picker = _Picker(gallery: gallery, holdsItsAnswer: true);
  await _pumpOver(tester, note, picker: picker);
  await _startAddingImages(tester);
  if (typing) {
    await tester.showKeyboard(find.byType(TextField).last);
    await _frames(tester);
  }
  await tester.tap(find.bySemanticsLabel('More'));
  await _frames(tester);
  await tester.tap(find.widgetWithText(ListTile, 'Delete'));
  await _frames(tester);
  final held = note.holdsTheNextAttach();
  picker.answer();
  await _frames(tester);
  await tester.tap(find.widgetWithText(TextButton, 'Delete'));
  await _frames(tester);
  return held;
}

/// Add image with the picker's answer held, then the more sheet's
/// Delete and Delete in its question, all before the picker answers:
/// the Trash meets a pick still being decoded, with nothing sent yet.
Future<void> _trashBeforeThePickerAnswers(
  WidgetTester tester,
  _Note note,
  _Picker picker,
) async {
  await _pumpOver(tester, note, picker: picker);
  await _startAddingImages(tester);
  await tester.tap(find.bySemanticsLabel('More'));
  await _frames(tester);
  await tester.tap(find.widgetWithText(ListTile, 'Delete'));
  await _frames(tester);
  await tester.tap(find.widgetWithText(TextButton, 'Delete'));
  await _frames(tester);
}

/// Whether one `Trash` reached the core, after `CloseNote` did.
bool _trashedAfterTheClose(_Note note) {
  final commands = note.client.commands;
  final close = commands.indexWhere((each) => each is Command_CloseNote);
  final trash = commands.indexWhere((each) => each is Command_Trash);
  return _trashes(note) == 1 && close >= 0 && trash > close;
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

    testWidgets('a picture that meets a stopped core locks the note: the '
        "picture's sentence is said last, and a tap says the lock's", (
      tester,
    ) async {
      final note = _Note(body: 'milk')
        ..attachThrows = const CoreUnavailable(
          kind: CoreUnavailableKind.stopped,
          message: 'the thread that owned the session is gone',
        );
      await _pump(tester, note, picker: _Picker(gallery: _three));

      await _add(tester, 'Add image');

      expect(find.text('That picture could not be attached.'), findsOneWidget);
      check(
        tester.widgetList<TextField>(find.byType(TextField)).last.readOnly,
      ).isTrue();
      check(_attaches(note)).length.equals(1);
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(TextField).last);
      await tester.pumpAndSettle();
      expect(
        find.text(
          'The app could not reach its own core, so this note cannot be '
          'edited.',
        ),
        findsOneWidget,
      );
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

    testWidgets('a picture the server does not hold is a grey box that opens '
        'the viewer, whose Delete takes it off the note', (tester) async {
      final note = _Note(pictures: [pictureOf('p1')], notStored: true);
      final presence = SyncPresence(core: note.client, syncNow: () async {});
      await presence.readStatus();
      await _pump(tester, note, presence: presence);
      expect(find.byType(RawImage), findsNothing);
      expect(find.bySemanticsLabel(AttachmentTile.retryLabel), findsNothing);

      await tester.tap(find.byType(AttachmentTile));
      await tester.pumpAndSettle();
      expect(find.byType(AttachmentViewer), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Delete this image'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();

      check(
        note.operations.whereType<Operation_RemoveAttachment>().map(
          (operation) => operation.hash,
        ),
      ).deepEquals(['p1']);
      expect(find.byType(AttachmentViewer), findsNothing);
      expect(find.byType(AttachmentTile), findsNothing);
    });

    testWidgets('opening a note listed as not stored asks for its picture '
        'again, though a load of it failed, and draws the bytes that came', (
      tester,
    ) async {
      final note = _Note(pictures: [pictureOf('p1')], notStored: true);
      final presence = SyncPresence(core: note.client, syncNow: () async {});
      await presence.readStatus();
      await _pumpOver(tester, note, presence: presence);
      check(note.bytesAsked).equals(1);
      expect(find.byType(RawImage), findsNothing);
      await _backOut(tester);
      final askedBefore = note.bytesAsked;

      note.bytesOnServer = threeByTwoPng;
      await tester.tap(find.text('make a note'));
      await _untilDrawn(tester);
      await tester.pumpAndSettle();

      check(note.bytesAsked).equals(askedBefore + 1);
      expect(find.byType(RawImage), findsOneWidget);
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

    testWidgets('a lock that lands while the viewer is up leaves it up, '
        'with its Delete gone', (tester) async {
      final note = _Note(pictures: [pictureOf('p1')]);
      await _pump(tester, note);
      await tester.tap(find.byType(AttachmentTile));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Delete this image'), findsOneWidget);

      note.refusesReads = const Failure.internal(message: 'would not read');
      note.client.raise(
        const CoreEvent.noteChanged(noteId: _noteId, origin: Origin.remote()),
      );
      await tester.pumpAndSettle();

      expect(find.byType(AttachmentViewer), findsOneWidget);
      expect(find.bySemanticsLabel('Delete this image'), findsNothing);
    });

    testWidgets("a lock that lands while the viewer's Delete asks closes "
        'the question and leaves the viewer up', (tester) async {
      final note = _Note(pictures: [pictureOf('p1')]);
      await _pump(tester, note);
      await tester.tap(find.byType(AttachmentTile));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Delete this image'));
      await tester.pumpAndSettle();
      expect(find.text('Delete this image?'), findsOneWidget);

      note.refusesReads = const Failure.internal(message: 'would not read');
      note.client.raise(
        const CoreEvent.noteChanged(noteId: _noteId, origin: Origin.remote()),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('Delete this image?', skipOffstage: false),
        findsNothing,
      );
      expect(find.byType(AttachmentViewer), findsOneWidget);
      check(note.operations.whereType<Operation_RemoveAttachment>()).isEmpty();
    });
  });

  group('the mark in an open note', () {
    testWidgets('an owed picture on a full account says it waits for space, '
        'from the presence handed in', (tester) async {
      final note = _Note(
        pictures: [pictureOf('p1', delivery: Delivery.owed)],
        accountState: AccountState.full,
      );
      final presence = SyncPresence(core: note.client, syncNow: () async {});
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

  group('back while a pick is out waits for the pick', () {
    testWidgets('back with the first of three attaches held keeps the route '
        'until all three answered, then pops, saying nothing', (tester) async {
      final records = _recorded();
      final note = _Note();
      await _pumpOver(tester, note, picker: _Picker(gallery: _three));
      final held = note.holdsTheNextAttach();
      await _startAddingImages(tester);

      await _pressBack(tester);
      expect(find.byType(NoteEditorScreen), findsOneWidget);
      held.complete();
      await tester.pumpAndSettle();

      expect(find.byType(NoteEditorScreen), findsNothing);
      check(note.pictures).length.equals(3);
      check(_attaches(note)).length.equals(3);
      check(_closedAfterTheAttaches(note)).isTrue();
      expect(find.byType(SnackBar), findsNothing);
      check(_severe(records)).isEmpty();
    });

    testWidgets('back while the picker has not answered waits for its '
        'three, then pops', (tester) async {
      final records = _recorded();
      final note = _Note();
      final picker = _Picker(gallery: _three, holdsItsAnswer: true);
      await _pumpOver(tester, note, picker: picker);
      await _startAddingImages(tester);

      await _pressBack(tester);
      expect(find.byType(NoteEditorScreen), findsOneWidget);
      check(note.client.commands.whereType<Command_CloseNote>()).isEmpty();
      picker.answer();
      await tester.pumpAndSettle();

      expect(find.byType(NoteEditorScreen), findsNothing);
      check(note.pictures).length.equals(3);
      check(_closedAfterTheAttaches(note)).isTrue();
      expect(find.byType(SnackBar), findsNothing);
      check(_severe(records)).isEmpty();
    });

    testWidgets('back, then the second of three refused too large: said '
        'over the screen underneath once the route has popped', (tester) async {
      final note = _Note();
      await _pumpOver(tester, note, picker: _Picker(gallery: _three));
      final held = note.holdsTheNextAttach();
      await _startAddingImages(tester);

      await _pressBack(tester);
      note.refusesAttachNumbered[2] = _tooLarge;
      held.complete();
      await tester.pumpAndSettle();

      expect(find.byType(NoteEditorScreen), findsNothing);
      expect(find.text('make a note'), findsOneWidget);
      expect(find.text('That picture is too large to attach.'), findsOneWidget);
      check(note.pictures).length.equals(2);
    });

    testWidgets('an attach sent before back and refused after it is said '
        'over the screen underneath', (tester) async {
      final note = _Note();
      await _pumpOver(tester, note, picker: _Picker(gallery: [_picked(4, 3)]));
      final held = note.holdsTheNextAttach();
      await _startAddingImages(tester);
      check(_attaches(note)).isEmpty();

      await _pressBack(tester);
      note.refusesAttach = _tooLarge;
      held.complete();
      await tester.pumpAndSettle();

      expect(find.byType(NoteEditorScreen), findsNothing);
      expect(find.text('That picture is too large to attach.'), findsOneWidget);
    });

    testWidgets('an attach refused after a second back popped at once is '
        'still said over the screen underneath', (tester) async {
      final note = _Note();
      await _pumpOver(tester, note, picker: _Picker(gallery: [_picked(4, 3)]));
      final held = note.holdsTheNextAttach();
      await _startAddingImages(tester);

      await _pressBack(tester);
      await _pressBack(tester);
      expect(find.byType(NoteEditorScreen), findsNothing);
      note.refusesAttach = _tooLarge;
      held.complete();
      await tester.pumpAndSettle();

      expect(find.text('That picture is too large to attach.'), findsOneWidget);
    });

    testWidgets('an attach sent before back and answered after it is on the '
        'note, closed after it, and nothing is said', (tester) async {
      final note = _Note();
      await _pumpOver(tester, note, picker: _Picker(gallery: [_picked(4, 3)]));
      final held = note.holdsTheNextAttach();
      await _startAddingImages(tester);

      await _pressBack(tester);
      held.complete();
      await tester.pumpAndSettle();

      expect(find.byType(NoteEditorScreen), findsNothing);
      check(note.pictures).length.equals(1);
      check(_closedAfterTheAttaches(note)).isTrue();
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('the second back pops at once, and the pick finishes behind '
        'it', (tester) async {
      final records = _recorded();
      final note = _Note();
      await _pumpOver(tester, note, picker: _Picker(gallery: _three));
      final held = note.holdsTheNextAttach();
      await _startAddingImages(tester);

      await _pressBack(tester);
      await _pressBack(tester);
      expect(find.byType(NoteEditorScreen), findsNothing);
      held.complete();
      await tester.pumpAndSettle();

      check(note.pictures).length.equals(3);
      check(_closedAfterTheAttaches(note)).isTrue();
      check(
        note.client.commands.whereType<Command_CloseNote>(),
      ).length.equals(1);
      check(_severe(records)).isEmpty();
    });

    testWidgets('text typed after back while a pick is held is neither '
        'shown nor sent', (tester) async {
      final note = _Note();
      await _pumpOver(tester, note, picker: _Picker(gallery: _three));
      final held = note.holdsTheNextAttach();
      await _startAddingImages(tester);
      await tester.showKeyboard(find.byType(TextField).last);
      await _frames(tester);

      await _pressBack(tester);
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'milk and eggs',
          selection: TextSelection.collapsed(offset: 13),
        ),
      );
      await _frames(tester);

      final body = tester.widget<TextField>(find.byType(TextField).last);
      check(body.controller!.text).equals('milk');
      check(body.readOnly).isTrue();
      held.complete();
      await tester.pumpAndSettle();
      check(
        note.operations.where((each) => each is! Operation_AttachPicture),
      ).isEmpty();
      expect(find.byType(NoteEditorScreen), findsNothing);
    });

    testWidgets('the more sheet is not offered while back waits for a pick, '
        'so nothing is deleted and nothing said', (tester) async {
      final note = _Note();
      final picker = _Picker(gallery: _three, holdsItsAnswer: true);
      await _pumpOver(tester, note, picker: picker);
      await _startAddingImages(tester);

      await _pressBack(tester);
      await tester.tap(find.bySemanticsLabel('More'));
      await _frames(tester);

      expect(find.text('Delete'), findsNothing);
      picker.answer();
      await tester.pumpAndSettle();
      check(note.client.commands.whereType<Command_Trash>()).isEmpty();
      check(note.pictures).length.equals(3);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('a picker that never answers holds the session open, and a '
        'second back still pops', (tester) async {
      final note = _Note();
      final picker = _Picker(gallery: _three, holdsItsAnswer: true);
      await _pumpOver(tester, note, picker: picker);
      await _startAddingImages(tester);

      await _pressBack(tester);
      await _pressBack(tester);

      expect(find.byType(NoteEditorScreen), findsNothing);
      check(note.client.commands.whereType<Command_CloseNote>()).isEmpty();
    });

    testWidgets('a new note with no words, back mid-pick, is kept with its '
        'three pictures', (tester) async {
      final note = _Note(body: '');
      await _pumpMade(tester, note, picker: _Picker(gallery: _three));
      final held = note.holdsTheNextAttach();
      await _startAddingImages(tester);

      await _pressBack(tester);
      held.complete();
      await tester.pumpAndSettle();

      expect(find.byType(NoteEditorScreen), findsNothing);
      check(note.pictures).length.equals(3);
      check(_trashes(note)).equals(0);
      expect(find.text('Empty note discarded'), findsNothing);
    });

    testWidgets('a new note with no words whose three pictures were all '
        'refused is discarded, and says so at once', (tester) async {
      final note = _Note(body: '')..refusesEveryAttach = _tooLarge;
      await _pumpMade(tester, note, picker: _Picker(gallery: _three));
      final held = note.holdsTheNextAttach();
      await _startAddingImages(tester);

      await _pressBack(tester);
      held.complete();
      await tester.pumpAndSettle();

      check(_trashes(note)).equals(1);
      expect(find.text('Empty note discarded'), findsOneWidget);
      expect(find.text('3 pictures are too large to attach.'), findsNothing);
    });

    testWidgets('a new note with no words, back pressed twice mid-pick and '
        'every picture refused: the discard is said at once', (tester) async {
      final note = _Note(body: '')..refusesEveryAttach = _tooLarge;
      final picker = _Picker(gallery: _three, holdsItsAnswer: true);
      await _pumpMade(tester, note, picker: picker);
      await _startAddingImages(tester);

      await _pressBack(tester);
      await _pressBack(tester);
      expect(find.byType(NoteEditorScreen), findsNothing);
      check(_trashes(note)).equals(0);
      picker.answer();
      await tester.pumpAndSettle();

      expect(find.text('make a note'), findsOneWidget);
      check(_trashes(note)).equals(1);
      check(
        note.client.commands.whereType<Command_CloseNote>(),
      ).length.equals(1);
      expect(find.text('Empty note discarded'), findsOneWidget);
      expect(find.text('3 pictures are too large to attach.'), findsNothing);
    });

    testWidgets('the bar shows while a pick is out, and is gone once it has '
        'answered', (tester) async {
      final note = _Note();
      final picker = _Picker(gallery: _three, holdsItsAnswer: true);
      await _pumpOver(tester, note, picker: picker);
      expect(find.byType(LinearProgressIndicator), findsNothing);

      await _startAddingImages(tester);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      picker.answer();
      await tester.pumpAndSettle();

      expect(find.byType(LinearProgressIndicator), findsNothing);
      check(note.pictures).length.equals(3);
    });

    testWidgets('a note trashed elsewhere while a pick is out takes none of '
        'it, and nothing about the pictures replaces the trash sentence', (
      tester,
    ) async {
      final records = _recorded();
      final note = _Note();
      final picker = _Picker(gallery: _three, holdsItsAnswer: true);
      await _pumpOver(tester, note, picker: picker);
      await _startAddingImages(tester);

      note.trashedAt = 1;
      note.client.raise(
        const CoreEvent.noteChanged(noteId: _noteId, origin: Origin.remote()),
      );
      await _frames(tester);
      expect(find.text('This note was moved to Trash.'), findsOneWidget);
      picker.answer();
      await _frames(tester);

      check(_attaches(note)).isEmpty();
      expect(find.text('This note was moved to Trash.'), findsOneWidget);
      expect(find.textContaining('could not be attached'), findsNothing);
      check(_severe(records)).isEmpty();
    });
  });

  group('a Trash while a pick is out waits for the pick', () {
    testWidgets('all three pictures go on before the session closes, then '
        'the note is trashed and the screen beneath offers Undo', (
      tester,
    ) async {
      final records = _recorded();
      final note = _Note();
      final held = await _trashWhileAnAttachIsHeld(tester, note, _three);

      held.complete();
      await tester.pumpAndSettle();

      expect(find.byType(NoteEditorScreen), findsNothing);
      expect(find.text('make a note'), findsOneWidget);
      expect(find.text(_trashNotice), findsOneWidget);
      expect(find.widgetWithText(SnackBarAction, 'Undo'), findsOneWidget);
      check(note.pictures).length.equals(3);
      check(_closedAfterTheAttaches(note)).isTrue();
      check(_trashedAfterTheClose(note)).isTrue();
      check(_severe(records)).isEmpty();
    });

    testWidgets('a picture refused too large in flight is said first, and '
        'the notice with Undo replaces it', (tester) async {
      final note = _Note()..refusesAttachNumbered[1] = _tooLarge;
      final trash = note.client.holdTheTrash();
      final held = await _trashWhileAnAttachIsHeld(tester, note, _three);

      held.complete();
      await _frames(tester);
      expect(find.text('That picture is too large to attach.'), findsOneWidget);
      trash.complete();
      await tester.pumpAndSettle();

      expect(find.text('That picture is too large to attach.'), findsNothing);
      expect(find.text(_trashNotice), findsOneWidget);
      expect(find.widgetWithText(SnackBarAction, 'Undo'), findsOneWidget);
      check(note.pictures).length.equals(2);
      check(_trashedAfterTheClose(note)).isTrue();
    });

    testWidgets('a picture the decoder cannot read is said first, and the '
        'notice with Undo replaces it', (tester) async {
      final note = _Note();
      final trash = note.client.holdTheTrash();
      final held = await _trashWhileAnAttachIsHeld(tester, note, [
        _picked(40, 30),
        const UnreadablePicture(),
        _picked(20, 20),
      ]);

      held.complete();
      await _frames(tester);
      expect(
        find.text('That picture is in a format this app cannot show.'),
        findsOneWidget,
      );
      trash.complete();
      await tester.pumpAndSettle();

      expect(find.text(_trashNotice), findsOneWidget);
      expect(find.widgetWithText(SnackBarAction, 'Undo'), findsOneWidget);
      check(note.pictures).length.equals(2);
      check(_trashedAfterTheClose(note)).isTrue();
    });

    testWidgets('a picture that cannot be read, decoded after the Delete, '
        'leaves the notice and its Undo showing', (tester) async {
      final note = _Note();
      final picker = _Picker(
        gallery: const [UnreadablePicture()],
        holdsItsAnswer: true,
      );
      await _trashBeforeThePickerAnswers(tester, note, picker);

      picker.answer();
      await tester.pumpAndSettle();

      expect(find.byType(NoteEditorScreen), findsNothing);
      expect(find.text(_trashNotice), findsOneWidget);
      expect(find.widgetWithText(SnackBarAction, 'Undo'), findsOneWidget);
      expect(
        find.text('That picture is in a format this app cannot show.'),
        findsNothing,
      );
      check(_trashedAfterTheClose(note)).isTrue();
    });

    testWidgets('while it waits for the picker, More opens no sheet', (
      tester,
    ) async {
      final note = _Note();
      final picker = _Picker(gallery: _three, holdsItsAnswer: true);
      await _trashBeforeThePickerAnswers(tester, note, picker);

      await tester.tap(find.bySemanticsLabel('More'));
      await _frames(tester);

      expect(find.widgetWithText(ListTile, 'Delete'), findsNothing);
      picker.answer();
      await tester.pumpAndSettle();
      check(note.pictures).length.equals(3);
      check(_trashedAfterTheClose(note)).isTrue();
    });

    testWidgets('while it waits the fields are read-only, and typing is '
        'neither shown nor sent', (tester) async {
      final note = _Note();
      final held = await _trashWhileAnAttachIsHeld(
        tester,
        note,
        _three,
        typing: true,
      );

      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'milk and eggs',
          selection: TextSelection.collapsed(offset: 13),
        ),
      );
      await _frames(tester);

      final body = tester.widget<TextField>(find.byType(TextField).last);
      check(body.controller!.text).equals('milk');
      check(body.readOnly).isTrue();
      held.complete();
      await tester.pumpAndSettle();
      check(
        note.operations.where((each) => each is! Operation_AttachPicture),
      ).isEmpty();
      check(_trashedAfterTheClose(note)).isTrue();
    });

    testWidgets('back while it waits pops the editor once, and the notice '
        'still follows the trash', (tester) async {
      final note = _Note();
      final held = await _trashWhileAnAttachIsHeld(tester, note, _three);

      await _pressBack(tester);
      expect(find.byType(NoteEditorScreen), findsNothing);
      held.complete();
      await tester.pumpAndSettle();

      expect(find.text('make a note'), findsOneWidget);
      expect(find.text(_trashNotice), findsOneWidget);
      expect(find.widgetWithText(SnackBarAction, 'Undo'), findsOneWidget);
      check(note.pictures).length.equals(3);
      check(
        note.client.commands.whereType<Command_CloseNote>(),
      ).length.equals(1);
      check(_trashedAfterTheClose(note)).isTrue();
    });

    testWidgets('Undo brings the note back with all three pictures', (
      tester,
    ) async {
      final note = _Note();
      final held = await _trashWhileAnAttachIsHeld(tester, note, _three);
      held.complete();
      await tester.pumpAndSettle();

      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();

      check(note.client.commands.whereType<Command_Restore>()).length.equals(1);
      check(note.trashedAt).isNull();
      check(note.pictures).length.equals(3);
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

    testWidgets('a delete that meets a stopped core is logged as severe, '
        'with what the bridge failed it with', (tester) async {
      final records = recorded();
      const thrown = CoreUnavailable(
        kind: CoreUnavailableKind.stopped,
        message: 'the thread that owned the session is gone',
      );
      final note = _Note(pictures: [pictureOf('p1')])..removeThrows = thrown;
      await _pump(tester, note);

      await tester.tap(find.byType(AttachmentTile));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Delete this image'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();

      // The editor's lock logs the same failure once under its own name.
      final record = records
          .where((each) => each.loggerName == 'NotePictures')
          .single;
      check(record.level).equals(Level.SEVERE);
      check(record.message).equals('could not delete a picture');
      check(record.error).identicalTo(thrown);
      check(record.stackTrace).isNotNull();
    });
  });

  test('the fake refuses a Trash, Restore or DeleteForever naming another '
      'note, as the core does', () async {
    final note = _Note(trashedAt: 1);
    const other = 'note-2';

    final answers = [
      for (final command in const [
        Command.trash(noteId: other),
        Command.restore(noteId: other),
        Command.deleteForever(noteId: other),
      ])
        await note.client.send(command).reply,
    ];

    check(answers).deepEquals([
      for (var i = 0; i < 3; i++)
        const Reply.refused(failure: Failure.noSuchNote(noteId: other)),
    ]);
  });
}
