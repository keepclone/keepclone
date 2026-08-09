import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../data/document_repository.dart';
import '../../data/label_repository.dart';
import '../../data/note_repository.dart';
import '../../domain/editor_session.dart';
import '../labels/labels_screen.dart';
import 'note_editor_style.dart';
import 'widgets/label_chip_input.dart';

/// Hosts one [EditorSession] for the lifetime of this screen. The session
/// is opened in [initState] and disposed in [dispose], which is what gives
/// undo/redo a fresh history every time a note is opened (architecture.md).
class NoteEditorScreen extends StatefulWidget {
  const NoteEditorScreen({super.key, required this.noteId});

  final String noteId;

  @override
  State<NoteEditorScreen> createState() => _NoteEditorScreenState();
}

class _NoteEditorScreenState extends State<NoteEditorScreen> {
  late final Future<EditorSession> _sessionFuture;
  EditorSession? _session;
  // Created here rather than when the session arrives: opening a note is
  // asynchronous and the screen can be popped before it finishes, and a
  // controller that always exists is one dispose() cannot get wrong.
  final TextEditingController _titleController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _sessionFuture = EditorSession.open(
      noteId: widget.noteId,
      noteRepository: context.read<NoteRepository>(),
      labelRepository: context.read<LabelRepository>(),
      documentRepository: context.read<DocumentRepository>(),
    ).then(_adoptSession);
  }

  /// Takes ownership of a freshly opened [session], or disposes it.
  ///
  /// Opening cannot be cancelled, so a session can still arrive after the
  /// screen is gone. Nothing else holds it at that point, so this is the
  /// only place its subscription can be closed and its pending document
  /// write flushed.
  EditorSession _adoptSession(EditorSession session) {
    if (!mounted) {
      session.dispose();
      return session;
    }
    _titleController.text = session.note.title;
    _session = session;
    session.addListener(_onSessionChanged);
    return session;
  }

  void _onSessionChanged() {
    if (!mounted) return;
    final title = _session?.note.title ?? '';
    if (_titleController.text != title) {
      _titleController.text = title;
    }
    setState(() {});
  }

  @override
  void dispose() {
    _session?.removeListener(_onSessionChanged);
    _session?.dispose();
    _titleController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<EditorSession>(
      future: _sessionFuture,
      builder: (context, snapshot) {
        final session = snapshot.data;
        if (session == null) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }
        return Scaffold(
          appBar: AppBar(
            actions: [
              IconButton(
                tooltip: 'Undo',
                icon: const Icon(Icons.undo),
                onPressed: session.canUndo ? session.undo : null,
              ),
              IconButton(
                tooltip: 'Redo',
                icon: const Icon(Icons.redo),
                onPressed: session.canRedo ? session.redo : null,
              ),
              IconButton(
                tooltip: 'Labels',
                icon: const Icon(Icons.label_outline),
                onPressed: () async {
                  await Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) =>
                          LabelsScreen.select(noteId: widget.noteId),
                    ),
                  );
                  await session.reloadNote();
                },
              ),
              IconButton(
                tooltip: session.note.pinned ? 'Unpin' : 'Pin',
                icon: Icon(
                  session.note.pinned
                      ? Icons.push_pin
                      : Icons.push_pin_outlined,
                ),
                onPressed: session.togglePinned,
              ),
              IconButton(
                tooltip: session.note.archived ? 'Unarchive' : 'Archive',
                icon: Icon(
                  session.note.archived
                      ? Icons.unarchive
                      : Icons.archive_outlined,
                ),
                onPressed: session.toggleArchived,
              ),
            ],
          ),
          body: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: _titleController,
                  style: Theme.of(context).textTheme.headlineSmall,
                  decoration: const InputDecoration(
                    hintText: 'Title',
                    border: InputBorder.none,
                  ),
                  onChanged: session.updateTitle,
                ),
                LabelChipInput(
                  labels: session.labels,
                  onAdd: session.addLabelNamed,
                  onRemove: session.removeLabel,
                ),
                const Divider(),
                Expanded(
                  child: AppFlowyEditor(
                    editorState: session.editorState,
                    editorStyle: noteEditorStyle(Theme.of(context)),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
