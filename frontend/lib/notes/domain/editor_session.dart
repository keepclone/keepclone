import 'dart:async';
import 'dart:convert';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';

import '../data/document_repository.dart';
import '../data/label_repository.dart';
import '../data/note_repository.dart';
import 'label_entry.dart';
import 'label_index.dart';
import 'note.dart';

/// Owns one opened note's [EditorState] for the lifetime of the editing
/// screen (architecture.md's `EditorSession`): loading, applying edits,
/// persisting, and undo/redo. Undo/redo needs no extra bookkeeping here —
/// [EditorState.undoManager] is already a fresh instance per [EditorState],
/// so disposing this session destroys the undo history for free.
class EditorSession extends ChangeNotifier {
  EditorSession._({
    required Note note,
    required LabelIndex labelIndex,
    required this.editorState,
    required NoteRepository noteRepository,
    required LabelRepository labelRepository,
    required DocumentRepository documentRepository,
    Logger? logger,
  }) : _note = note,
       _labelIndex = labelIndex,
       _noteRepository = noteRepository,
       _labelRepository = labelRepository,
       _documentRepository = documentRepository,
       _logger = logger ?? Logger('EditorSession') {
    _subscription = editorState.transactionStream.listen(_onTransaction);
  }

  static Future<EditorSession> open({
    required String noteId,
    required NoteRepository noteRepository,
    required LabelRepository labelRepository,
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
      labelIndex: await labelRepository.index(),
      editorState: EditorState(document: document),
      noteRepository: noteRepository,
      labelRepository: labelRepository,
      documentRepository: documentRepository,
    );
  }

  Note _note;
  LabelIndex _labelIndex;
  final EditorState editorState;
  final NoteRepository _noteRepository;
  final LabelRepository _labelRepository;
  final DocumentRepository _documentRepository;
  final Logger _logger;
  late final StreamSubscription<EditorTransactionValue> _subscription;

  Note get note => _note;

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

  /// Attaches a label by name, creating it if the account has never used it.
  ///
  /// Typing a name is how most labels come into existence, so the label
  /// domain decides which id that name means -- including reusing the id of
  /// one that was in the trash.
  Future<void> addLabelNamed(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    final labelId = await _labelRepository.idForName(trimmed);
    if (_note.labelIds.contains(labelId)) return;
    await _noteRepository.addLabel(noteId: _note.id, labelId: labelId);
    _note = _note.copyWith(labelIds: [..._note.labelIds, labelId]);
    await _refreshLabels();
  }

  Future<void> removeLabel(String labelId) async {
    await _noteRepository.removeLabel(noteId: _note.id, labelId: labelId);
    _note = _note.copyWith(
      labelIds: _note.labelIds.where((id) => id != labelId).toList(),
    );
    await _refreshLabels();
  }

  Future<void> _refreshLabels() async {
    _labelIndex = await _labelRepository.index();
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
    await _refreshLabels();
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
