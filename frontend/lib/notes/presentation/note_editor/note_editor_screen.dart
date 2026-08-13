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
import 'widgets/editor_bottom_bar.dart';
import 'widgets/hashtag_label_picker.dart';
import 'widgets/markup_toolbar.dart';
import 'widgets/note_label_chips.dart';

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
///
/// The app bar carries what acts on the note as a record — pin and archive.
/// Everything else is [EditorBottomBar]'s, including the entries whose
/// features are not built yet.
///
/// **Deleting is this screen's, though the control is the bar's.** It is the
/// one action that ends the screen, and the bar has neither the route to pop
/// nor a messenger to offer the undo on.
///
/// **The bottom strip holds one of two rows**, and this screen is what
/// chooses: the action bar, or the [MarkupToolbar] its underlined-A button
/// asks for. The choice lives here because the other half of it already
/// does — a note this device may not write gets the action bar whatever was
/// showing, so a note frozen by sync mid-edit falls back rather than leaving
/// live formatting controls over a document that would refuse them.
class NoteEditorScreen extends StatefulWidget {
  const NoteEditorScreen({
    super.key,
    required this.noteId,
    this.justCreated = false,
  });

  final String noteId;

  /// Whether this screen was opened on a note created for it.
  ///
  /// Set by whoever created the note, because it is the only thing that
  /// knows: backing out of such a note with nothing written in it discards
  /// it, while an existing note the user emptied is an edit and stays. The
  /// note itself cannot say which it is.
  final bool justCreated;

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
  bool _formatting = false;

  @override
  void initState() {
    super.initState();
    _sessionFuture = EditorSession.open(
      noteId: widget.noteId,
      noteService: context.read<NoteService>(),
      labelService: context.read<LabelService>(),
      justCreated: widget.justCreated,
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
            // Pin and archive, and nothing else: undo, redo and labels are
            // the bottom bar's, and one screen offering two controls for one
            // action is worse than either of them alone.
            actions: [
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
            child: HashtagLabelPicker(
              editorState: session.editorState,
              labels: session.labelIndex,
              enabled: !readOnly,
              onChosen: session.completeHashtag,
              child: AppFlowyEditor(
                editorState: session.editorState,
                editorStyle: noteEditorStyle(Theme.of(context)),
                // Still selectable and copyable, which is what a note
                // the user may read and not write should be.
                editable: !readOnly,
                header: _Header(
                  attention: attention,
                  titleController: _titleController,
                  onTitleChanged: session.updateTitle,
                  readOnly: readOnly,
                ),
                footer: NoteLabelChips(
                  labels: session.labels,
                  onOpenLabels: () =>
                      openLabelSelection(context, noteId: widget.noteId),
                  enabled: !readOnly,
                ),
              ),
            ),
          ),
          bottomNavigationBar: _bottomStrip(session, readOnly: readOnly),
        );
      },
    );
  }

  /// Moves the note to the trash, leaves the editor, and offers the undo.
  ///
  /// Trashing is an ordinary edit that syncs as a snapshot, so there is
  /// nothing here to confirm and nothing that has to reach the server before
  /// the screen may close
  /// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`). The note simply
  /// leaves the list, which watches for trashed notes leaving it.
  ///
  /// The navigator and the messenger are read before the write, because both
  /// are found through a context whose route is about to be gone. The
  /// messenger is the app's rather than this screen's, so the notice outlives
  /// the pop and lands over the list — where the user is by the time they
  /// decide they did not mean it.
  Future<void> _trashNote() async {
    final notes = context.read<NoteService>();
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    await notes.trash(widget.noteId);
    navigator.pop();
    final notice = SnackBar(
      content: const Text('Note moved to trash'),
      // A restore rather than an unwind: it clears the stamp and queues a
      // snapshot of its own, which is what makes the undo reach the other
      // devices too.
      action: SnackBarAction(
        label: 'Undo',
        onPressed: () => notes.restore(widget.noteId),
      ),
    );
    messenger.showSnackBar(notice);
  }

  Widget _bottomStrip(EditorSession session, {required bool readOnly}) {
    if (_formatting && !readOnly) {
      return MarkupToolbar(
        editorState: session.editorState,
        onClose: () => setState(() => _formatting = false),
      );
    }
    return EditorBottomBar(
      noteId: widget.noteId,
      lastEditedAt: session.note.updatedAt,
      canUndo: session.canUndo,
      canRedo: session.canRedo,
      onUndo: session.undo,
      onRedo: session.redo,
      onMarkup: () => setState(() => _formatting = true),
      onDelete: _trashNote,
      readOnly: readOnly,
    );
  }
}

/// Everything above the body: what is outstanding about the note, and its
/// title.
///
/// It rides in the editor's `header` for the same reason the labels ride in
/// its `footer` — with the labels inside the editor's scroll container there
/// is nothing left outside it, and a title pinned over a body that scrolled
/// under it would be a note in two pieces. Keep scrolls the title away too.
class _Header extends StatelessWidget {
  const _Header({
    required this.attention,
    required this.titleController,
    required this.onTitleChanged,
    required this.readOnly,
  });

  final RecordAttention? attention;
  final TextEditingController titleController;
  final ValueChanged<String> onTitleChanged;
  final bool readOnly;

  @override
  Widget build(BuildContext context) {
    final record = attention;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (record != null) _AttentionStrip(record: record, readOnly: readOnly),
        TextField(
          controller: titleController,
          readOnly: readOnly,
          style: Theme.of(context).textTheme.headlineSmall,
          decoration: const InputDecoration(
            hintText: 'Title',
            border: InputBorder.none,
          ),
          onChanged: onTitleChanged,
        ),
      ],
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
