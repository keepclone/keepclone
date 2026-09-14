import 'dart:typed_data';

import 'package:checks/checks.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/theme/app_theme.dart';
import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/notes/domain/note_attachment.dart';
import 'package:keepclone/notes/presentation/attachments/attachment_tile.dart';
import 'package:keepclone/notes/presentation/attachments/attachment_viewer.dart';
import 'package:keepclone/notes/presentation/note_editor/note_editor_screen.dart';
import 'package:keepclone/sync/data/blob_repository.dart';
import 'package:keepclone/sync/domain/blob_envelope.dart';
import 'package:keepclone/sync/domain/blob_service.dart';
import 'package:keepclone/sync/domain/blob_store.dart';
import 'package:keepclone/sync/domain/blob_transport.dart';

import '../support/test_blobs.dart';
import '../support/test_harness.dart';
import '../support/test_keys.dart';

NoteAttachment _picture(int number) => NoteAttachment(
  ciphertextHash: '$number'.padLeft(64, 'e'),
  mime: 'image/png',
  width: 100,
  height: 100,
);

/// The viewer over a list a test can shorten, standing in for the editor's
/// own watch of the note.
class _Host extends StatefulWidget {
  const _Host({required this.attachments, required this.initialIndex});

  final List<NoteAttachment> attachments;
  final int initialIndex;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  late List<NoteAttachment> _attachments = widget.attachments;

  /// What the note's own watch would emit after a detach: the same list,
  /// minus the reference.
  Future<void> _remove(NoteAttachment attachment) async {
    setState(() => _attachments = [..._attachments]..remove(attachment));
  }

  @override
  Widget build(BuildContext context) => AttachmentViewer(
    attachments: _attachments,
    initialIndex: widget.initialIndex,
    blobService: () => null,
    onRemove: _remove,
  );
}

Widget _wrap(Widget child) => MaterialApp(theme: AppTheme.light(), home: child);

/// An account that hands back bytes other than the ones asked for.
class _AnswersOtherBytes implements BlobTransport {
  @override
  Future<BlobDownload> download(String ciphertextHash) async =>
      BlobArrived(Uint8List.fromList(const [9, 9, 9]));

  @override
  Future<void> upload(String ciphertextHash, List<int> bytes) async =>
      throw StateError('this test uploads nothing');

  @override
  Future<void> delete(String ciphertextHash) async =>
      throw StateError('this test deletes nothing');
}

/// An account the bytes have not reached yet.
class _HoldsNothingYet implements BlobTransport {
  @override
  Future<BlobDownload> download(String ciphertextHash) async =>
      const BlobNotYetOnAccount();

  @override
  Future<void> upload(String ciphertextHash, List<int> bytes) async =>
      throw StateError('this test uploads nothing');

  @override
  Future<void> delete(String ciphertextHash) async =>
      throw StateError('this test deletes nothing');
}

void main() {
  group('what the viewer opens on', () {
    testWidgets('the picture that was tapped, not the first one', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(
          AttachmentViewer(
            attachments: [for (var n = 1; n <= 4; n++) _picture(n)],
            initialIndex: 2,
            blobService: () => null,
          ),
        ),
      );
      await tester.pump();

      check(find.text('Image 3 of 4').evaluate()).isNotEmpty();
    });

    testWidgets('and swiping runs through the list it was handed', (
      tester,
    ) async {
      // Which list that is, is the collage's order: the caller packs it the
      // way the grid drew it (`attachment_grid_plan.dart`).
      await tester.pumpWidget(
        _wrap(
          AttachmentViewer(
            attachments: [for (var n = 1; n <= 4; n++) _picture(n)],
            initialIndex: 0,
            blobService: () => null,
          ),
        ),
      );
      await tester.pump();

      await tester.fling(find.byType(PageView), const Offset(-400, 0), 1000);
      await tester.pumpAndSettle();

      check(find.text('Image 2 of 4').evaluate()).isNotEmpty();
    });

    testWidgets('a single picture is not counted at its owner', (tester) async {
      await tester.pumpWidget(
        _wrap(
          AttachmentViewer(
            attachments: [_picture(1)],
            initialIndex: 0,
            blobService: () => null,
          ),
        ),
      );
      await tester.pump();

      check(find.text('Image').evaluate()).isNotEmpty();
    });
  });

  group('what the viewer says about a picture', () {
    testWidgets('bytes that are not the ones the note named cannot be '
        'displayed, and the words say only that', (tester) async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final pipeline = BlobService(
        envelope: BlobEnvelope(suite: testSuite(), keyring: testKeyring()),
        store: BlobStore(
          repository: BlobRepository(database),
          bytes: InMemoryBlobBytes(),
        ),
        transport: _AnswersOtherBytes(),
      );
      imageCache.clear();

      await tester.runAsync(() async {
        await tester.pumpWidget(
          _wrap(
            AttachmentViewer(
              attachments: [_picture(1)],
              initialIndex: 0,
              blobService: () => pipeline,
            ),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();

      check(
        find.text('This image cannot be displayed.').evaluate(),
      ).isNotEmpty();
      check(
        tester
            .widget<Icon>(find.byIcon(Icons.broken_image_outlined))
            .semanticLabel,
      ).equals('This image cannot be displayed');
    });

    testWidgets('a picture the account holds nothing at yet is waited for, '
        'not called broken', (tester) async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final pipeline = BlobService(
        envelope: BlobEnvelope(suite: testSuite(), keyring: testKeyring()),
        store: BlobStore(
          repository: BlobRepository(database),
          bytes: InMemoryBlobBytes(),
        ),
        transport: _HoldsNothingYet(),
      );
      imageCache.clear();

      await tester.runAsync(() async {
        await tester.pumpWidget(
          _wrap(
            AttachmentViewer(
              attachments: [_picture(2)],
              initialIndex: 0,
              blobService: () => pipeline,
            ),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();

      check(find.byIcon(Icons.broken_image_outlined).evaluate()).isEmpty();
    });
  });

  group('deleting the one on screen', () {
    testWidgets('asks first, and cancelling keeps every picture', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(
          _Host(
            attachments: [for (var n = 1; n <= 3; n++) _picture(n)],
            initialIndex: 0,
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.byTooltip('Delete'));
      await tester.pumpAndSettle();
      check(find.text('Delete this image?').evaluate()).isNotEmpty();

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      check(find.text('Delete this image?').evaluate()).isEmpty();
      check(find.text('Image 1 of 3').evaluate()).isNotEmpty();
    });

    testWidgets('and dismissing the question deletes nothing either', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(_Host(attachments: [_picture(1), _picture(2)], initialIndex: 0)),
      );
      await tester.pump();

      await tester.tap(find.byTooltip('Delete'));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();

      check(find.text('Image 1 of 2').evaluate()).isNotEmpty();
    });

    testWidgets('confirming takes it out of what the viewer is swiping '
        'across', (tester) async {
      await tester.pumpWidget(
        _wrap(
          _Host(
            attachments: [for (var n = 1; n <= 3; n++) _picture(n)],
            initialIndex: 0,
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.byTooltip('Delete'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Delete'));
      await tester.pumpAndSettle();

      check(find.text('Image 1 of 2').evaluate()).isNotEmpty();
    });

    testWidgets('and deleting the last one closes the screen', (tester) async {
      await tester.pumpWidget(
        _wrap(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) =>
                      _Host(attachments: [_picture(1)], initialIndex: 0),
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Delete'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Delete'));
      await tester.pumpAndSettle();

      check(find.byType(AttachmentViewer).evaluate()).isEmpty();
      check(find.text('open').evaluate()).isNotEmpty();
    });

    testWidgets('while a note that refuses edits offers no deletion at all', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(
          AttachmentViewer(
            attachments: [_picture(1)],
            initialIndex: 0,
            blobService: () => null,
          ),
        ),
      );
      await tester.pump();

      check(find.byTooltip('Delete').evaluate()).isEmpty();
    });
  });

  group('from the editor', () {
    testWithHarness('tapping a picture opens the viewer over the note', (
      tester,
      harness,
    ) async {
      final note = await harness.noteService.createNote();
      await harness.noteService.attach(note.id, _picture(1));
      await harness.syncModule.refreshStatus();
      await tester.pumpWidget(harness.wrap(NoteEditorScreen(noteId: note.id)));
      await tester.pumpAndSettle();

      check(find.byType(AttachmentTile).evaluate()).isNotEmpty();
      await tester.tap(find.byType(AttachmentTile).first);
      await tester.pumpAndSettle();

      check(find.byType(AttachmentViewer).evaluate()).isNotEmpty();
    });

    testWithHarness('and deleting there, once confirmed, takes the picture '
        'off the note and owes the account its delete', (
      tester,
      harness,
    ) async {
      final note = await harness.noteService.createNote();
      await harness.noteService.attach(note.id, _picture(1));
      await harness.database
          .into(harness.database.blobs)
          .insert(
            BlobsCompanion.insert(
              ciphertextHash: _picture(1).ciphertextHash,
              sizeBytes: 4,
              storedAt: DateTime.utc(2026, 9, 11),
            ),
          );
      await harness.syncModule.refreshStatus();
      await tester.pumpWidget(harness.wrap(NoteEditorScreen(noteId: note.id)));
      await tester.pumpAndSettle();

      await tester.tap(find.byType(AttachmentTile).first);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Delete'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Delete'));
      await tester.pumpAndSettle();

      check(
        await harness.database.select(harness.database.noteAttachments).get(),
      ).isEmpty();
      check(
        await harness.database.select(harness.database.blobs).get(),
      ).isEmpty();
      check(
        (await harness.database
                .select(harness.database.pendingBlobDeletes)
                .get())
            .map((row) => row.ciphertextHash),
      ).deepEquals([_picture(1).ciphertextHash]);
    });

    testWithHarness('and cancelling there leaves the note as it was', (
      tester,
      harness,
    ) async {
      final note = await harness.noteService.createNote();
      await harness.noteService.attach(note.id, _picture(1));
      await harness.syncModule.refreshStatus();
      await tester.pumpWidget(harness.wrap(NoteEditorScreen(noteId: note.id)));
      await tester.pumpAndSettle();

      await tester.tap(find.byType(AttachmentTile).first);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Delete'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      check(
        await harness.database.select(harness.database.noteAttachments).get(),
      ).length.equals(1);
      check(
        await harness.database
            .select(harness.database.pendingBlobDeletes)
            .get(),
      ).isEmpty();
      check(find.byType(AttachmentViewer).evaluate()).isNotEmpty();
    });

    testWithHarness('a picture the account says is deleted leaves the viewer '
        'and the grid, and stays on the note', (tester, harness) async {
      final note = await harness.noteService.createNote();
      await harness.noteService.attach(note.id, _picture(1));
      await harness.noteService.attach(note.id, _picture(2));
      await harness.syncModule.refreshStatus();
      await tester.pumpWidget(harness.wrap(NoteEditorScreen(noteId: note.id)));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(AttachmentTile).first);
      await tester.pumpAndSettle();
      check(find.text('Image 1 of 2').evaluate()).isNotEmpty();

      harness.services.blobStore.rememberDeletedOnAccount(
        _picture(1).ciphertextHash,
      );
      await tester.pumpAndSettle();

      check(find.text('Image').evaluate()).isNotEmpty();
      await tester.pageBack();
      await tester.pumpAndSettle();
      check(find.byType(AttachmentTile).evaluate()).length.equals(1);
      check(find.byIcon(Icons.broken_image_outlined).evaluate()).isEmpty();
      // Drawing is all it changed: the note still names both.
      check(
        await harness.database.select(harness.database.noteAttachments).get(),
      ).length.equals(2);
      check(
        await harness.database
            .select(harness.database.pendingBlobDeletes)
            .get(),
      ).isEmpty();
    });

    testWithHarness('a picture not on the server yet wears the mark in the '
        'grid and in the viewer, and loses it once the server confirms, '
        'without the screen being left', (tester, harness) async {
      final note = await harness.noteService.createNote();
      await harness.noteService.attach(note.id, _picture(1));
      await harness.services.blobStore.storeAttached(
        ciphertextHash: _picture(1).ciphertextHash,
        bytes: const [1, 2, 3],
      );
      await tester.pumpWidget(harness.wrap(NoteEditorScreen(noteId: note.id)));
      await tester.pumpAndSettle();
      Finder mark() => find.bySemanticsLabel('Not uploaded yet');

      check(mark().evaluate()).length.equals(1);
      await tester.tap(find.byType(AttachmentTile).first);
      await tester.pumpAndSettle();
      check(find.byType(AttachmentViewer).evaluate()).isNotEmpty();
      check(mark().evaluate()).length.equals(1);

      await harness.services.blobStore.confirmUploaded(
        _picture(1).ciphertextHash,
      );
      await tester.pumpAndSettle();

      check(mark().evaluate()).isEmpty();
      await tester.pageBack();
      await tester.pumpAndSettle();
      check(find.byType(AttachmentTile).evaluate()).length.equals(1);
      check(mark().evaluate()).isEmpty();
    });

    testWithHarness('a picture too large for the server says why in the '
        'viewer, and its Delete takes it off the note', (
      tester,
      harness,
    ) async {
      final note = await harness.noteService.createNote();
      await harness.noteService.attach(note.id, _picture(1));
      await harness.services.blobStore.storeAttached(
        ciphertextHash: _picture(1).ciphertextHash,
        bytes: const [1, 2, 3],
      );
      await harness.services.blobStore.markTooLarge(_picture(1).ciphertextHash);
      await tester.pumpWidget(harness.wrap(NoteEditorScreen(noteId: note.id)));
      await tester.pumpAndSettle();

      check(
        find.bySemanticsLabel('Too large to upload').evaluate(),
      ).length.equals(1);
      await tester.tap(find.byType(AttachmentTile).first);
      await tester.pumpAndSettle();
      check(
        find
            .text('Too large for this server. Delete it from the note.')
            .evaluate(),
      ).isNotEmpty();
      check(
        find.bySemanticsLabel('Too large to upload').evaluate(),
      ).length.equals(1);

      await tester.tap(find.byTooltip('Delete'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Delete'));
      await tester.pumpAndSettle();

      check(
        await harness.database.select(harness.database.noteAttachments).get(),
      ).isEmpty();
      check(
        await harness.database.select(harness.database.blobs).get(),
      ).isEmpty();
    });

    testWithHarness('a picture waiting for space says so in the viewer, and '
        'nothing once there is room', (tester, harness) async {
      final note = await harness.noteService.createNote();
      await harness.noteService.attach(note.id, _picture(1));
      await harness.services.blobStore.storeAttached(
        ciphertextHash: _picture(1).ciphertextHash,
        bytes: const [1, 2, 3],
      );
      harness.syncModule.reportAccountStorage(full: true, figure: null);
      await tester.pumpWidget(harness.wrap(NoteEditorScreen(noteId: note.id)));
      await tester.pumpAndSettle();
      const caption = 'Waiting for space on your account.';

      check(
        find.bySemanticsLabel('Not uploaded yet, waiting for space').evaluate(),
      ).length.equals(1);
      await tester.tap(find.byType(AttachmentTile).first);
      await tester.pumpAndSettle();
      check(find.text(caption).evaluate()).isNotEmpty();

      harness.syncModule.reportAccountStorage(full: false, figure: null);
      await tester.pumpAndSettle();

      check(find.text(caption).evaluate()).isEmpty();
      check(
        find.bySemanticsLabel('Not uploaded yet').evaluate(),
      ).length.equals(1);
    });

    testWithHarness('a trashed note offers no deletion', (
      tester,
      harness,
    ) async {
      final note = await harness.noteService.createNote();
      await harness.noteService.attach(note.id, _picture(1));
      await harness.noteService.trash(note.id);
      await harness.syncModule.refreshStatus();
      await tester.pumpWidget(harness.wrap(NoteEditorScreen(noteId: note.id)));
      await tester.pumpAndSettle();

      await tester.tap(find.byType(AttachmentTile).first);
      await tester.pumpAndSettle();

      check(find.byType(AttachmentViewer).evaluate()).isNotEmpty();
      check(find.byTooltip('Delete').evaluate()).isEmpty();
    });
  });
}
