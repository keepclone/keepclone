import 'dart:async';
import 'dart:convert';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';

import '../data/document_repository.dart';
import '../data/note_repository.dart';
import 'note.dart';

/// Owns one opened note's [EditorState] for the lifetime of the editing
/// screen (architecture.md's `EditorSession`): loading, applying edits,
/// persisting, and undo/redo. Undo/redo needs no extra bookkeeping here —
/// [EditorState.undoManager] is already a fresh instance per [EditorState],
/// so disposing this session destroys the undo history for free.
class EditorSession extends ChangeNotifier {
  EditorSession._({
    required Note note,
    required this.editorState,
    required NoteRepository noteRepository,
    required DocumentRepository documentRepository,
    Logger? logger,
  }) : _note = note,
       _noteRepository = noteRepository,
       _documentRepository = documentRepository,
       _logger = logger ?? Logger('EditorSession') {
    _subscription = editorState.transactionStream.listen(_onTransaction);
  }

  static Future<EditorSession> open({
    required String noteId,
    required NoteRepository noteRepository,
    required DocumentRepository documentRepository,
  }) async {
    final note = await noteRepository.getNote(noteId);
    if (note == null) {
      throw StateError('Note $noteId does not exist');
    }
    final documentJson = await documentRepository.loadDocumentJson(noteId);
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
      editorState: EditorState(document: document),
      noteRepository: noteRepository,
      documentRepository: documentRepository,
    );
  }

  Note _note;
  final EditorState editorState;
  final NoteRepository _noteRepository;
  final DocumentRepository _documentRepository;
  final Logger _logger;
  late final StreamSubscription<EditorTransactionValue> _subscription;

  Note get note => _note;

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

  Future<void> updateTitle(String title) async {
    await _noteRepository.updateTitle(_note.id, title);
    _note = _note.copyWith(title: title, updatedAt: DateTime.now());
    notifyListeners();
  }

  Future<void> togglePinned() async {
    await _noteRepository.togglePinned(_note.id);
    _note = _note.copyWith(pinned: !_note.pinned);
    notifyListeners();
  }

  Future<void> toggleArchived() async {
    await _noteRepository.toggleArchived(_note.id);
    _note = _note.copyWith(archived: !_note.archived);
    notifyListeners();
  }

  Future<void> addLabel(String label) async {
    if (label.isEmpty || _note.labels.contains(label)) return;
    await _noteRepository.addLabel(_note.id, label);
    _note = _note.copyWith(labels: [..._note.labels, label]);
    notifyListeners();
  }

  Future<void> removeLabel(String label) async {
    await _noteRepository.removeLabel(_note.id, label);
    _note = _note.copyWith(
      labels: _note.labels.where((l) => l != label).toList(),
    );
    notifyListeners();
  }

  /// Re-reads the note from storage.
  ///
  /// The session keeps its own copy so an edit does not wait on a round
  /// trip, which means a change made elsewhere -- the label picker, or a
  /// pulled snapshot -- is invisible to it until it looks again.
  Future<void> reloadNote() async {
    final latest = await _noteRepository.getNote(_note.id);
    if (latest == null) return;
    _note = latest;
    notifyListeners();
  }

  void _onTransaction(EditorTransactionValue value) {
    final (time, _, _) = value;
    if (time != TransactionTime.after) return;
    // The transaction itself is not forwarded: it drives undo/redo locally
    // and signals that something changed, while what gets persisted and
    // synced is the resulting document snapshot.
    unawaited(
      _documentRepository
          .recordTransaction(
            noteId: _note.id,
            documentJson: editorState.document.toJson(),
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

  @override
  void dispose() {
    unawaited(_subscription.cancel());
    unawaited(_documentRepository.flushPending(_note.id));
    super.dispose();
  }
}
