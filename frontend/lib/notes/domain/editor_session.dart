import 'dart:async';
import 'dart:convert';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';

import '../../sync/domain/blob_service.dart';
import 'attachable_image.dart';
import 'label_entry.dart';
import 'label_hashtag.dart';
import 'label_index.dart';
import 'label_service.dart';
import 'note.dart';
import 'note_attachment.dart';
import 'note_copy_mark.dart';
import 'note_service.dart';

/// The default [EditorSession.open] pipeline: an app with nobody signed in.
///
/// A session opens on a note either way -- reading one needs no keys -- and
/// it is attaching that has nothing to seal with.
BlobService? _noBlobService() => null;

/// Owns one opened note's [EditorState] for the lifetime of the editing
/// screen (`frontend/doc/architecture/editor.md`): loading, applying edits,
/// persisting, and undo/redo. Undo/redo needs no extra bookkeeping here —
/// [EditorState.undoManager] is already a fresh instance per [EditorState],
/// so disposing this session destroys the undo history for free.
///
/// **Everything but the document is read, never mirrored.** The note and the
/// label set arrive from the database and are only ever replaced by what it
/// says; a mutator writes and waits for the row to come back rather than
/// patching what it just sent. What that buys is a session that cannot
/// disagree with the list beside it, and one that sees a change it did not
/// make — a label attached on the labels screen, a version pulled from the
/// account, a note purged out from under it.
class EditorSession extends ChangeNotifier {
  EditorSession._({
    required Note note,
    required LabelIndex labelIndex,
    required EditorState editorState,
    required NoteService noteService,
    required LabelService labelService,
    required BlobService? Function() blobService,
    required bool justCreated,
    Logger? logger,
  }) : _note = note,
       _labelIndex = labelIndex,
       _editorState = editorState,
       _noteService = noteService,
       _labelService = labelService,
       _blobService = blobService,
       _justCreated = justCreated,
       _logger = logger ?? Logger('EditorSession') {
    _watchDocument();
    _noteService.beginSession(_note.id);
    _noteChanges = _noteService.watchNote(_note.id).listen(_showNote);
    _labelChanges = _labelService.watchIndex().listen(_showLabels);
    _copyMarks = _noteService.watchCopyMarks().listen(_showCopyMark);
    _attachmentChanges = _noteService
        .watchAttachments(_note.id)
        .listen(_showAttachments);
    _remoteApplies = _noteService.remoteApplies
        .where((noteId) => noteId == _note.id)
        .listen((_) => unawaited(_showWhatArrived()));
  }

  /// Opens [noteId] for editing.
  ///
  /// [justCreated] says the note was made for this session and has never been
  /// anything else, which is what lets closing it throw it away when nothing
  /// was ever typed into it. An existing note the user emptied is an edit,
  /// not a discard, so it defaults to false — the answer that keeps notes.
  ///
  /// [blobService] is **asked** for the account's attachment pipeline rather
  /// than handed one, for the reason `BlobImage` is: it belongs to one
  /// session of the account and is rebuilt when that changes, so a session
  /// holding one directly would go on sealing under the previous account's
  /// keys. It answers null with nobody signed in, which is the default —
  /// a session that can do everything a note needs except attach.
  static Future<EditorSession> open({
    required String noteId,
    required NoteService noteService,
    required LabelService labelService,
    BlobService? Function() blobService = _noBlobService,
    bool justCreated = false,
  }) async {
    final note = await noteService.getNote(noteId);
    if (note == null) {
      throw StateError('Note $noteId does not exist');
    }
    final documentJson = await noteService.loadDocumentJson(noteId);
    final document = documentJson == null
        // withInitialText: true seeds one empty paragraph node. Without it,
        // Document.blank() has zero nodes and there is nowhere for a cursor
        // to go, making a brand new note untappable/uneditable.
        ? Document.blank(withInitialText: true)
        : Document.fromJson(
            Map<String, Object>.from(
              jsonDecode(documentJson) as Map<String, Object?>,
            ),
          );
    final labelIndex = await labelService.index();
    return EditorSession._(
      note: note,
      labelIndex: labelIndex,
      editorState: EditorState(document: document),
      noteService: noteService,
      labelService: labelService,
      blobService: blobService,
      justCreated: justCreated,
    );
  }

  Note _note;
  LabelIndex _labelIndex;
  NoteCopyMark? _copyMark;
  List<NoteAttachment> _attachments = const [];
  EditorState _editorState;
  final NoteService _noteService;
  final LabelService _labelService;
  final BlobService? Function() _blobService;

  /// Whether this session opened on a note that had just been created for it.
  final bool _justCreated;

  final Logger _logger;

  /// Every write this session started and nobody is waiting for. See
  /// [_track].
  final Set<Future<Object?>> _outstandingWrites = {};

  late StreamSubscription<EditorTransactionValue> _subscription;
  late final StreamSubscription<Note?> _noteChanges;
  late final StreamSubscription<LabelIndex> _labelChanges;
  late final StreamSubscription<Map<String, NoteCopyMark>> _copyMarks;
  late final StreamSubscription<List<NoteAttachment>> _attachmentChanges;
  late final StreamSubscription<String> _remoteApplies;

  /// The state the editor widget is built from.
  ///
  /// Not final: a version arriving from the account replaces the document,
  /// and AppFlowy's `Document` belongs to its [EditorState] — so showing a
  /// new one means a new state, and the widget picks it up through
  /// `didUpdateWidget` when this session notifies.
  EditorState get editorState => _editorState;

  Note get note => _note;

  /// The conflict this note is one side of, or null when it is not one.
  ///
  /// Watched rather than read from [note], because the mark is a fact about
  /// *two* notes: whether there is still a counterpart to compare against is
  /// not on this row (`notes/data/note_repository.dart`). Watching it is also
  /// what makes the strip go away by itself when the conflict is settled from
  /// another device or from the list.
  NoteCopyMark? get copyMark => _copyMark;

  /// The account's whole label set, which is what a picker offers from.
  LabelIndex get labelIndex => _labelIndex;

  /// The blobs the note holds, in the note's own order.
  ///
  /// Watched rather than read off [note], because they are another table:
  /// the editor's own note watch deliberately does not join them
  /// (`notes/data/note_repository.dart`). Watching is also what empties the
  /// grid when the viewer removes one, and what fills it when a version
  /// arrives from the account.
  ///
  /// The order here is the record's. Drawing them newest first is the
  /// collage's own rule and belongs to the packer
  /// (`presentation/attachments/attachment_grid_plan.dart`).
  List<NoteAttachment> get attachments => _attachments;

  /// The note's labels, resolved to the ones worth showing.
  ///
  /// The note stores raw ids; an id whose label was trashed, merged away or
  /// purged simply contributes no chip.
  List<ActiveLabel> get labels => _labelIndex.activeOf(_note.labelIds);

  bool get canUndo => editorState.undoManager.undoStack.isNonEmpty;
  bool get canRedo => editorState.undoManager.redoStack.isNonEmpty;

  void undo() {
    editorState.undoManager.undo();
    notifyListeners();
  }

  void redo() {
    editorState.undoManager.redo();
    notifyListeners();
  }

  Future<void> updateTitle(String title) {
    final write = _noteService.updateTitle(_note.id, title);
    _track(write);
    return write;
  }

  Future<void> togglePinned() => _noteService.togglePinned(_note.id);

  Future<void> toggleArchived() => _noteService.toggleArchived(_note.id);

  /// Gives the note a colour, or takes it away with null for Default.
  ///
  /// Nothing is mirrored here: the new colour arrives back through the note
  /// watch like every other field, which is what keeps this session and the
  /// list beside it from disagreeing.
  Future<void> setColour(String? colour) =>
      _noteService.setColour(_note.id, colour);

  /// Attaches a label by name, creating it if the account has never used it.
  ///
  /// Typing a name is how most labels come into existence, so the label
  /// domain decides which id that name means -- including reusing the id of
  /// one that was in the trash.
  Future<void> addLabelNamed(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    final labelId = await _labelService.idForName(trimmed);
    if (_note.labelIds.contains(labelId)) return;
    await _noteService.addLabel(noteId: _note.id, labelId: labelId);
  }

  Future<void> removeLabel(String labelId) =>
      _noteService.removeLabel(noteId: _note.id, labelId: labelId);

  /// Takes a blob off the note, and deletes it.
  ///
  /// **Deleting is final**: the blob goes on this device and on the server
  /// at the next flush, and no undo brings it back
  /// (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §5) -- which
  /// is why the viewer asks first. Nothing is mirrored here either: the
  /// shorter list arrives back through the attachment watch, like every
  /// other field.
  Future<void> detachBlob(String ciphertextHash) =>
      _noteService.detach(_note.id, ciphertextHash);

  /// Makes closing wait for [work] before it settles the note.
  ///
  /// **A pick of several pictures is one gesture and several writes**, and
  /// between two of them there is a moment when nothing at all is
  /// outstanding. A close landing in that gap would find the note empty and
  /// discard it, and the pictures still coming would land on a note in the
  /// trash — so the caller that knows the pick is one thing says so, once,
  /// and the close waits for the whole of it ([_track]).
  ///
  /// Failures stay with whoever started the work; this copy only marks time.
  void settleBehind(Future<Object?> work) => _track(work);

  /// Puts a picture on the note: describes [bytes], seals them into a blob,
  /// and names that blob on the record.
  ///
  /// **Three steps and one write.** The three have to happen in this order —
  /// nothing may be sealed before it has been judged, and nothing may be
  /// referenced before it is sealed — and the close has to wait for all
  /// three, because a note that lost the race ends up trashed for holding
  /// nothing while its picture arrives a second later ([_track]).
  ///
  /// Nothing is mirrored here either: the longer list arrives back through
  /// the attachment watch, which is what puts the picture on screen.
  ///
  /// Reaches no network. Sealing is local, so a device with no connection
  /// attaches exactly as one with it and the bytes go out at the next flush
  /// (`doc/adr/0014-attachments-as-content-addressed-blobs.md`).
  ///
  /// Throws [ImageRefused] for a picture this client will not take — which is
  /// the caller's to report, because it is an answer to something the user
  /// just did.
  Future<void> attachImage(Uint8List bytes) {
    final write = _attachImage(bytes);
    _track(write);
    return write;
  }

  Future<void> _attachImage(Uint8List bytes) async {
    final blobs = _blobService();
    if (blobs == null) {
      throw StateError('a picture cannot be sealed with nobody signed in');
    }
    final image = await AttachableImage.from(bytes);
    final ciphertextHash = await blobs.attach(image.bytes);
    await _noteService.attach(
      _note.id,
      NoteAttachment(
        ciphertextHash: ciphertextHash,
        mime: image.mime,
        width: image.width,
        height: image.height,
      ),
    );
  }

  /// Completes [located] with [name] and attaches the label of that name.
  ///
  /// One method deliberately: the body would otherwise say `#Wor` while the
  /// note carried "Work" for as long as it took the caller to do the second
  /// half, and nothing else here knows both the document and the label set.
  ///
  /// Only the span between the `#` and where the caret was is replaced, so a
  /// hashtag completed from inside a longer word keeps its tail.
  ///
  /// Takes where the hashtag *was* rather than reading the caret, because a
  /// picker outlives the frame that opened it. If the paragraph has since
  /// changed under it this writes nothing at all: a completion of text that
  /// is no longer there would corrupt the note to no purpose.
  Future<void> completeHashtag(LocatedHashtag located, String name) async {
    final hashtag = located.hashtag;
    final node = _editorState.getNodeAtPath(located.path);
    final text = node?.delta?.toPlainText();
    if (node == null || text == null) return;
    if (hashtag.end > text.length) return;
    if (text.substring(hashtag.start, hashtag.end) != hashtag.text) return;

    final transaction = _editorState.transaction
      ..replaceText(node, hashtag.start + 1, hashtag.query.length, name);
    await _editorState.apply(transaction);
    await addLabelNamed(name);
  }

  /// Takes the note as the database now has it.
  ///
  /// A null one is a note that no longer exists -- purged under the open
  /// editor. The last state it had is left on screen rather than blanked:
  /// the screen is about to close, and there is nothing better to show in
  /// the meantime.
  void _showNote(Note? latest) {
    if (latest == null) return;
    _note = latest;
    notifyListeners();
  }

  void _showCopyMark(Map<String, NoteCopyMark> marks) {
    final latest = marks[_note.id];
    if (latest == _copyMark) return;
    _copyMark = latest;
    notifyListeners();
  }

  void _showLabels(LabelIndex latest) {
    _labelIndex = latest;
    notifyListeners();
  }

  void _showAttachments(List<NoteAttachment> latest) {
    _attachments = latest;
    notifyListeners();
  }

  /// Shows the document of the version the account moved on to.
  ///
  /// Only the document: everything else about the arriving version reaches
  /// the session through the note watch, which does not need telling.
  ///
  /// Reached only when this session had nothing unassembled: a session
  /// mid-edit has the arriving version held instead, and never gets here
  /// (`doc/adr/0030-versions-arriving-under-a-live-editor.md`). So there is
  /// nothing of the user's to lose in the swap, and nothing being typed for
  /// it to interrupt.
  ///
  /// The document is replaced by replacing the whole [EditorState]:
  /// AppFlowy's `Document` is final on it, and an editor built around the
  /// old one is updated rather than rebuilt from scratch. The undo history
  /// goes with it, which is the honest outcome — it described a document
  /// this note no longer has.
  Future<void> _showWhatArrived() async {
    final documentJson = await _noteService.loadDocumentJson(_note.id);
    if (documentJson == null) return;
    // Not awaited, as everywhere else in this class: with nothing to unwind
    // `cancel()` completes on the root zone's microtask queue, which a widget
    // test's fake clock never turns, so awaiting it strands the swap in every
    // widget test (`frontend/doc/architecture/testing.md`). It takes effect
    // synchronously either way.
    unawaited(_subscription.cancel());
    _editorState = EditorState(
      document: Document.fromJson(
        Map<String, Object>.from(
          jsonDecode(documentJson) as Map<String, Object?>,
        ),
      ),
    );
    _watchDocument();
    notifyListeners();
  }

  void _watchDocument() {
    _subscription = _editorState.transactionStream.listen(_onTransaction);
  }

  void _onTransaction(EditorTransactionValue value) {
    final (time, _, _) = value;
    if (time != TransactionTime.after) return;
    // The transaction itself is not forwarded: it drives undo/redo locally
    // and signals that something changed, while what gets persisted and
    // synced is the resulting document snapshot.
    final write = _noteService
        .recordTransaction(
          noteId: _note.id,
          documentJson: _editorState.document.toJson(),
        )
        .catchError(
          (Object error, StackTrace stackTrace) => _logger.severe(
            'failed to persist transaction for note ${_note.id}',
            error,
            stackTrace,
          ),
        );
    _track(write);
    unawaited(write);
  }

  /// Remembers a write nobody is waiting for, so that closing can.
  ///
  /// The mutators that decide whether the note holds anything are
  /// fire-and-forget by construction: the title is driven by a text field's
  /// `onChanged`, the body by the editor's transaction stream, and a picture
  /// by a picker the user has already walked away from. None of them may make
  /// the UI wait. Closing reads what the note holds — to commit it, or to
  /// throw away a note nobody wrote in — so it has to happen behind all of
  /// them, or it reads the note as it was one keystroke ago and acts on that.
  ///
  /// **Every outstanding write, not just the newest.** Keystrokes are
  /// serialised by the database and finish in the order they start, so one
  /// slot was enough while they were the only writes here; sealing a
  /// photograph takes seconds, and a keystroke landing behind it would have
  /// replaced it — leaving the close to commit or discard a note whose
  /// picture had not arrived. Each write drops out again as it finishes, so
  /// the set is the work actually in flight and not a log of the session.
  ///
  /// Failures stay with whoever started the write; this copy only marks time.
  void _track(Future<Object?> write) {
    final tracked = write.catchError((Object _) => null);
    _outstandingWrites.add(tracked);
    unawaited(tracked.whenComplete(() => _outstandingWrites.remove(tracked)));
  }

  /// Ends the session, which is what settles the note.
  ///
  /// [NoteService.endSession] commits what was typed, or discards the note
  /// when this session created it and nothing was ever written in it, or --
  /// if a version waited out the session -- makes that version the note and
  /// the text on screen a conflict copy
  /// (`doc/adr/0030-versions-arriving-under-a-live-editor.md`). Started
  /// rather than awaited, for the reason the flush it replaces was: nothing
  /// may delay a screen closing.
  ///
  /// The discard is asked for here rather than by the screen, so that a
  /// session the screen never took ownership of -- popped before `open`
  /// finished -- settles the same way as one that was on screen.
  ///
  /// The settle is handed to [NoteService.trackSettle], so that signing out
  /// can wait for what a closed editor is still writing.
  @override
  void dispose() {
    unawaited(_subscription.cancel());
    unawaited(_noteChanges.cancel());
    unawaited(_labelChanges.cancel());
    unawaited(_copyMarks.cancel());
    unawaited(_attachmentChanges.cancel());
    unawaited(_remoteApplies.cancel());
    unawaited(_noteService.trackSettle(_settle()));
    super.dispose();
  }

  /// Ends the session once the last thing typed into it has landed
  /// ([_track]).
  ///
  /// Nothing but a sign-out waits on this, so a failure is logged rather
  /// than thrown into a zone with nobody to catch it — and nothing is lost
  /// by one either: a snapshot this does not take is still owed by
  /// `scheduled_snapshots` and taken at the next launch
  /// (`doc/adr/0016-snapshot-cadence-and-retention.md`), and a discard it
  /// does not make leaves a note that was never on the wire.
  Future<void> _settle() async {
    final pending = List<Future<Object?>>.of(_outstandingWrites);
    try {
      // Never awaited when there is nothing to wait for: with nothing written
      // this would otherwise await a pre-completed future, whose continuation
      // belongs to the root zone and never runs under a widget test's clock
      // (`frontend/doc/architecture/testing.md`).
      if (pending.isNotEmpty) await Future.wait(pending);
      await _noteService.endSession(_note.id, discardIfEmpty: _justCreated);
    } on Object catch (error, stackTrace) {
      _logger.severe('failed to settle note ${_note.id}', error, stackTrace);
    }
  }
}
