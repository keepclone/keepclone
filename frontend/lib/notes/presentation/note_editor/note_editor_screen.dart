import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../sync/domain/record_attention.dart';
import '../../../sync/domain/sync_status.dart';
import '../../../sync/presentation/record_attention_text.dart';
import '../../../sync/sync_module.dart';
import '../../domain/editor_session.dart';
import '../../domain/label_service.dart';
import '../../domain/note_service.dart';
import '../labels/labels_screen.dart';
import 'note_editor_style.dart';
import 'widgets/label_chip_input.dart';

/// Hosts one [EditorSession] for the lifetime of this screen. The session
/// is opened in [initState] and disposed in [dispose], which is what gives
/// undo/redo a fresh history every time a note is opened (architecture.md).
///
/// **A note this device may not write opens read-only**, and says so rather
/// than being hidden or silently swallowing edits
/// (`doc/adr/0024-unapplicable-records-are-quarantined.md`, "What the user
/// sees"). Read-only means every writing path at once — title, body,
/// labels, pin, archive — because they all assemble the same snapshot, so a
/// pin that quietly queued a row the gate would hold makes "read-only" a
/// lie.
///
/// A note whose version its own *domain* is holding is **not** one of those
/// (`doc/adr/0030-versions-arriving-under-a-live-editor.md`). That hold is
/// this editor's own, it clears when the screen closes, and this is the one
/// surface that mentions it at all.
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
      noteService: context.read<NoteService>(),
      labelService: context.read<LabelService>(),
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
    return ValueListenableBuilder<SyncStatus>(
      valueListenable: context.read<SyncModule>().status,
      builder: (context, status, _) {
        // Resolved once, here, rather than asked again by each control: the
        // whole screen has to agree about whether this note may be written.
        final attention = attentionFor(status, widget.noteId);
        return _buildScreen(context, attention);
      },
    );
  }

  Widget _buildScreen(BuildContext context, RecordAttention? attention) {
    final readOnly = attention?.isFrozen ?? false;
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
                // Nothing to do on the way back: the session watches both
                // the note and the label set, so whatever happened on that
                // screen is already here.
                onPressed: readOnly
                    ? null
                    : () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) =>
                              LabelsScreen.select(noteId: widget.noteId),
                        ),
                      ),
              ),
              IconButton(
                tooltip: session.note.pinned ? 'Unpin' : 'Pin',
                icon: Icon(
                  session.note.pinned
                      ? Icons.push_pin
                      : Icons.push_pin_outlined,
                ),
                onPressed: readOnly ? null : session.togglePinned,
              ),
              IconButton(
                tooltip: session.note.archived ? 'Unarchive' : 'Archive',
                icon: Icon(
                  session.note.archived
                      ? Icons.unarchive
                      : Icons.archive_outlined,
                ),
                onPressed: readOnly ? null : session.toggleArchived,
              ),
            ],
          ),
          body: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (attention != null)
                  _AttentionStrip(record: attention, readOnly: readOnly),
                TextField(
                  controller: _titleController,
                  readOnly: readOnly,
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
                  enabled: !readOnly,
                ),
                const Divider(),
                Expanded(
                  child: AppFlowyEditor(
                    editorState: session.editorState,
                    editorStyle: noteEditorStyle(Theme.of(context)),
                    // Still selectable and copyable, which is what a note
                    // the user may read and not write should be.
                    editable: !readOnly,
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

/// What is outstanding about this note, above the note itself.
///
/// Two shapes in one widget because they are one fact seen from different
/// distances: a record this device may not write is a fault and is coloured
/// as one, while an edit that has not gone out yet is ordinary — being
/// offline is an expected state here, not an error — and says so quietly.
class _AttentionStrip extends StatelessWidget {
  const _AttentionStrip({required this.record, required this.readOnly});

  final RecordAttention record;
  final bool readOnly;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colours = theme.colorScheme;
    final lines = editorNoticeFor(record);
    if (lines.isEmpty) return const SizedBox.shrink();
    final foreground = readOnly
        ? colours.onErrorContainer
        : colours.onSurfaceVariant;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: readOnly
            ? colours.errorContainer
            : colours.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final line in lines)
            Text(
              line,
              style: theme.textTheme.bodySmall?.copyWith(color: foreground),
            ),
        ],
      ),
    );
  }
}
