import 'dart:async';
import 'dart:convert';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';

import 'label_entry.dart';
import 'label_hashtag.dart';
import 'label_index.dart';
import 'label_service.dart';
import 'note.dart';
import 'note_service.dart';

/// Owns one opened note's [EditorState] for the lifetime of the editing
/// screen (architecture.md's `EditorSession`): loading, applying edits,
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
    Logger? logger,
  }) : _note = note,
       _labelIndex = labelIndex,
       _editorState = editorState,
       _noteService = noteService,
       _labelService = labelService,
       _logger = logger ?? Logger('EditorSession') {
    _watchDocument();
    _noteService.beginSession(_note.id);
    _noteChanges = _noteService.watchNote(_note.id).listen(_showNote);
    _labelChanges = _labelService.watchIndex().listen(_showLabels);
    _remoteApplies = _noteService.remoteApplies
        .where((noteId) => noteId == _note.id)
        .listen((_) => unawaited(_showWhatArrived()));
  }

  static Future<EditorSession> open({
    required String noteId,
    required NoteService noteService,
    required LabelService labelService,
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
    return EditorSession._(
      note: note,
      labelIndex: await labelService.index(),
      editorState: EditorState(document: document),
      noteService: noteService,
      labelService: labelService,
    );
  }

  Note _note;
  LabelIndex _labelIndex;
  EditorState _editorState;
  final NoteService _noteService;
  final LabelService _labelService;
  final Logger _logger;
  late StreamSubscription<EditorTransactionValue> _subscription;
  late final StreamSubscription<Note?> _noteChanges;
  late final StreamSubscription<LabelIndex> _labelChanges;
  late final StreamSubscription<String> _remoteApplies;

  /// The state the editor widget is built from.
  ///
  /// Not final: a version arriving from the account replaces the document,
  /// and AppFlowy's `Document` belongs to its [EditorState] — so showing a
  /// new one means a new state, and the widget picks it up through
  /// `didUpdateWidget` when this session notifies.
  EditorState get editorState => _editorState;

  Note get note => _note;

  /// The account's whole label set, which is what a picker offers from.
  LabelIndex get labelIndex => _labelIndex;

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

  Future<void> updateTitle(String title) =>
      _noteService.updateTitle(_note.id, title);

  Future<void> togglePinned() => _noteService.togglePinned(_note.id);

  Future<void> toggleArchived() => _noteService.toggleArchived(_note.id);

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

  void _showLabels(LabelIndex latest) {
    _labelIndex = latest;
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
    await _subscription.cancel();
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
    unawaited(
      _noteService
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
          ),
    );
  }

  /// Ends the session, which is what settles the note.
  ///
  /// [NoteService.endSession] either commits what was typed or, if a version
  /// waited out the session, makes that version the note and the text on
  /// screen a conflict copy
  /// (`doc/adr/0030-versions-arriving-under-a-live-editor.md`). Started
  /// rather than awaited, for the reason the flush it replaces was: nothing
  /// may delay a screen closing.
  @override
  void dispose() {
    unawaited(_subscription.cancel());
    unawaited(_noteChanges.cancel());
    unawaited(_labelChanges.cancel());
    unawaited(_remoteApplies.cancel());
    unawaited(_noteService.endSession(_note.id));
    super.dispose();
  }
}
