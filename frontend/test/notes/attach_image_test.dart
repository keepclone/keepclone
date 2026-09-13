import 'dart:async';
import 'dart:typed_data';

import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/domain/attachable_image.dart';
import 'package:keepclone/notes/domain/editor_session.dart';
import 'package:keepclone/notes/domain/label_service.dart';
import 'package:keepclone/notes/domain/note_attachment.dart';
import 'package:keepclone/notes/domain/note_service.dart';
import 'package:keepclone/notes/presentation/note_editor/attach_pictures.dart';
import 'package:keepclone/sync/data/blob_repository.dart';
import 'package:keepclone/sync/data/snapshot_queue.dart';
import 'package:keepclone/sync/domain/blob_bytes.dart';
import 'package:keepclone/sync/domain/blob_envelope.dart';
import 'package:keepclone/sync/domain/blob_service.dart';
import 'package:keepclone/sync/domain/blob_store.dart';
import 'package:keepclone/sync/domain/blob_transport.dart';

import '../support/test_blobs.dart';
import '../support/test_keys.dart';
import '../support/test_services.dart';
import 'attachable_image_test.dart' show aPng;

/// Blob bytes that can be made to take as long as a real seal does.
///
/// Sealing a photograph is the first write in this app that takes seconds,
/// and the close has to survive one being in flight. Holding the write here
/// rather than sleeping keeps the test exact: the seal finishes when the test
/// says so and never a microtask earlier.
class _HeldBlobBytes implements BlobBytes {
  final InMemoryBlobBytes _written = InMemoryBlobBytes();

  /// Completed to let a held write through. Null lets every write straight
  /// through, which is what most of these tests want.
  Completer<void>? gate;

  Map<String, List<int>> get written => _written.written;

  @override
  Future<void> write(String ciphertextHash, List<int> bytes) async {
    await gate?.future;
    return _written.write(ciphertextHash, bytes);
  }

  @override
  Future<List<int>?> read(String ciphertextHash) =>
      _written.read(ciphertextHash);

  @override
  Future<void> remove(String ciphertextHash) => _written.remove(ciphertextHash);
}

/// A server nothing in these tests reaches: attaching is local, and a device
/// with no connection has to attach exactly as one with it.
class _NoTransport implements BlobTransport {
  @override
  Future<void> upload(String ciphertextHash, List<int> bytes) async {
    throw StateError('attaching a picture reaches no server');
  }

  @override
  Future<Uint8List?> download(String ciphertextHash) async {
    throw StateError('attaching a picture reaches no server');
  }

  @override
  Future<List<StoredBlob>> storedSet() async {
    throw StateError('attaching a picture reaches no server');
  }

  @override
  Future<CollectionOutcome> collect({
    required int observedSeq,
    required List<String> ciphertextHashes,
  }) async {
    throw StateError('attaching a picture reaches no server');
  }
}

void main() {
  // The describer measures a picture through the engine's own reader.
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase database;
  late SnapshotQueue snapshotQueue;
  late NoteService noteService;
  late LabelService labelService;
  late _HeldBlobBytes blobBytes;
  late BlobStore blobStore;
  late BlobService blobService;

  setUp(() {
    database = AppDatabase(NativeDatabase.memory());
    // Long enough never to fire on its own: what these tests turn on is what
    // the note holds, not when a snapshot is taken.
    snapshotQueue = SnapshotQueue(database, debounce: const Duration(hours: 1));
    final services = TestServices(database, snapshotQueue);
    noteService = services.notes;
    labelService = services.labels;
    blobBytes = _HeldBlobBytes();
    blobStore = BlobStore(
      repository: BlobRepository(database),
      bytes: blobBytes,
    );
    blobService = BlobService(
      envelope: BlobEnvelope(suite: testSuite(), keyring: testKeyring()),
      store: blobStore,
      transport: _NoTransport(),
    );
  });

  tearDown(() async {
    snapshotQueue.dispose();
    await pumpEventQueue();
    await database.close();
  });

  Future<EditorSession> anOpenEditor(String noteId, {bool justCreated = true}) {
    return EditorSession.open(
      noteId: noteId,
      noteService: noteService,
      labelService: labelService,
      blobService: () => blobService,
      justCreated: justCreated,
    );
  }

  Future<List<NoteAttachment>> attachmentsOf(String noteId) =>
      noteService.watchAttachments(noteId).first;

  test('a picture goes onto the note with its type and its size', () async {
    final note = await noteService.createNote();
    final session = await anOpenEditor(note.id);
    addTearDown(session.dispose);

    await session.attachImage(await aPng(width: 64, height: 48));

    final held = await attachmentsOf(note.id);
    check(held).length.equals(1);
    check(held.single.mime).equals('image/png');
    check(held.single.width).equals(64);
    check(held.single.height).equals(48);
    // Sealed and kept here, so a device with no connection has the only copy.
    check(await blobStore.bytesOf(held.single.ciphertextHash)).isNotNull();
    check(
      await blobStore.pendingUploads(),
    ).deepEquals([held.single.ciphertextHash]);
  });

  test('the same picture attached twice is two blobs and two '
      'entries', () async {
    // Each entry is an attachment of its own, so removing one of them
    // leaves the other on the note.
    final note = await noteService.createNote();
    final session = await anOpenEditor(note.id);
    addTearDown(session.dispose);
    final picture = await aPng(width: 16, height: 16);

    await session.attachImage(picture);
    await session.attachImage(picture);

    final held = await attachmentsOf(note.id);
    check(held).length.equals(2);
    check(
      held.first.ciphertextHash,
    ).not((it) => it.equals(held.last.ciphertextHash));
    check(blobBytes.written).length.equals(2);
  });

  test('a picture this client will not take is refused, and nothing is '
      'sealed', () async {
    final note = await noteService.createNote();
    final session = await anOpenEditor(note.id);
    addTearDown(session.dispose);

    await check(
      session.attachImage(Uint8List.fromList([1, 2, 3, 4])),
    ).throws<ImageRefused>((it) {
      it
          .has((refusal) => refusal.reason, 'reason')
          .equals(ImageRefusal.cannotBeDrawn);
    });

    check(await attachmentsOf(note.id)).isEmpty();
    check(blobBytes.written).isEmpty();
  });

  test('closing the note while a picture is still sealing keeps both the '
      'note and the picture', () async {
    final note = await noteService.createNote();
    final session = await anOpenEditor(note.id);
    final sealing = Completer<void>();
    blobBytes.gate = sealing;

    // Picked, then closed before it could finish — which is what a user does
    // every time they pick a photograph and hit back.
    final attaching = session.attachImage(await aPng(width: 20, height: 20));
    session.dispose();
    sealing.complete();
    await attaching;
    await pumpEventQueue();

    // The note was created for this session and holds nothing but the
    // picture, so a settle that did not wait for the seal would have thrown
    // it away for being empty.
    check((await noteService.getNote(note.id))!.trashedAt).isNull();
    check(await attachmentsOf(note.id)).length.equals(1);
  });

  test(
    'every picture of a pick lands, even one closed in the middle of',
    () async {
      final note = await noteService.createNote();
      final session = await anOpenEditor(note.id);
      final pictures = [
        // Refused, so the first thing the close could wait for puts nothing on
        // the note: the two behind it are what keeps it.
        Uint8List.fromList([1, 2, 3, 4]),
        await aPng(width: 10, height: 10),
        await aPng(width: 11, height: 11),
      ];

      // Exactly as the editor screen starts one: the pick is handed over as
      // one piece of work, because it is one gesture.
      final attaching = attachPictures(pictures, session.attachImage);
      session.settleBehind(attaching);
      session.dispose();
      await attaching;
      await pumpEventQueue();

      check((await noteService.getNote(note.id))!.trashedAt).isNull();
      check(await attachmentsOf(note.id)).length.equals(2);
    },
  );

  test('a keystroke landing behind a seal does not take its place in the '
      'close', () async {
    final note = await noteService.createNote();
    final session = await anOpenEditor(note.id);
    final sealing = Completer<void>();
    blobBytes.gate = sealing;

    final attaching = session.attachImage(await aPng(width: 20, height: 20));
    // A write that starts later and finishes first. While the session
    // remembered only the newest, this is the one the close waited for — and
    // the note was discarded with the picture still in flight.
    await session.updateTitle('');
    session.dispose();
    sealing.complete();
    await attaching;
    await pumpEventQueue();

    check((await noteService.getNote(note.id))!.trashedAt).isNull();
    check(await attachmentsOf(note.id)).length.equals(1);
  });
}
