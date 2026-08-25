import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../note_editor/note_editor_screen.dart';
import 'trash_cubit.dart';
import 'trash_state.dart';
import 'widgets/trash_banner.dart';
import 'widgets/trash_confirmations.dart';
import 'widgets/trashed_note_card.dart';

/// The trash, on a screen of its own.
///
/// **Not a `NotesView` beside archive and label.** Once it has its own app
/// bar, no search field, no sort order, no column toggle, no create button,
/// its own card actions and its own tap, all it shares with the notes list is
/// a grid and an empty state -- and it is reached the way the settings and
/// labels screens are, by pushing a route from the drawer.
///
/// What a note here can still do is leave: back to the list, or out of the
/// account entirely. Both are the cubit's; this screen only asks first.
class TrashScreen extends StatelessWidget {
  const TrashScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return BlocProvider<TrashCubit>(
      create: (context) => TrashCubit(
        noteService: context.read(),
        settingsService: context.read(),
        devicePreferencesService: context.read(),
      ),
      child: const _TrashView(),
    );
  }
}

class _TrashView extends StatelessWidget {
  const _TrashView();

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<TrashCubit, TrashState>(
      builder: (context, state) => Scaffold(
        appBar: AppBar(
          title: const Text('Trash'),
          actions: [
            _TrashMenu(noteIds: [for (final item in state.notes) item.note.id]),
          ],
        ),
        body: Column(
          children: [
            if (!state.bannerDismissed)
              TrashBanner(
                window: state.trashWindow,
                onDismiss: context.read<TrashCubit>().dismissBanner,
              ),
            Expanded(child: _TrashBody(state: state)),
          ],
        ),
      ),
    );
  }
}

/// The app bar's overflow, holding the one action that is not a note's own.
///
/// Disabled on an empty trash rather than hidden, so the entry is where it
/// will be next time -- the same stance the drawer takes on a destination
/// that is not built yet.
class _TrashMenu extends StatelessWidget {
  const _TrashMenu({required this.noteIds});

  /// The trash as the screen is showing it, which is what the question
  /// counts and what it asks about. Ids rather than a length, because the
  /// history the act destroys is a question about *which* notes are going.
  final List<String> noteIds;

  int get count => noteIds.length;

  /// Asks, naming both how many notes go and how many other notes lose their
  /// past with them, then empties the trash.
  ///
  /// The count is read before the question rather than taken off the cards:
  /// one live copy can hold its past under two notes in the trash at once,
  /// and adding the per-card numbers up would count it twice.
  Future<void> _emptyTrash(BuildContext context) async {
    final cubit = context.read<TrashCubit>();
    final dependents = await cubit.countHistoryDependentsOf(noteIds);
    if (!context.mounted) return;
    final confirmed = await confirmEmptyTrash(
      context,
      count: count,
      historyDependents: dependents,
    );
    if (!confirmed) return;
    await cubit.emptyTrash();
  }

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<void>(
      tooltip: 'More',
      // The glyph `PopupMenuButton` would have built for itself, stated here
      // so that it can carry a name.
      icon: Icon(Icons.adaptive.more, semanticLabel: 'More'),
      // This button's context rather than the item's, deliberately: `onTap`
      // fires as the menu is being dismissed, and the confirmation is put up
      // from a route that outlives it.
      itemBuilder: (_) => [
        PopupMenuItem<void>(
          enabled: count > 0,
          onTap: () => _emptyTrash(context),
          child: const Text('Empty trash'),
        ),
      ],
    );
  }
}

/// The grid, or the empty state that replaces it.
class _TrashBody extends StatelessWidget {
  const _TrashBody({required this.state});

  final TrashState state;

  Future<void> _deleteForever(BuildContext context, String noteId) async {
    final cubit = context.read<TrashCubit>();
    final dependents = await cubit.countHistoryDependentsOf([noteId]);
    if (!context.mounted) return;
    final confirmed = await confirmDeleteForever(
      context,
      historyDependents: dependents,
    );
    if (!confirmed) return;
    await cubit.deleteForever(noteId);
  }

  @override
  Widget build(BuildContext context) {
    if (state.notes.isEmpty) {
      return const Center(child: Text('Nothing in Trash'));
    }

    final cubit = context.read<TrashCubit>();
    return GridView.builder(
      padding: const EdgeInsets.all(12),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        mainAxisExtent: 220,
        crossAxisSpacing: 12,
        mainAxisSpacing: 12,
      ),
      itemCount: state.notes.length,
      itemBuilder: (context, index) {
        final item = state.notes[index];
        final noteId = item.note.id;
        return TrashedNoteCard(
          key: ValueKey(noteId),
          item: item,
          historyDependents: state.historyDependents[noteId] ?? 0,
          // The same editor, which learns the note is trashed from the row it
          // already watches and refuses every edit accordingly.
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => NoteEditorScreen(noteId: noteId),
            ),
          ),
          onRestore: () => cubit.restore(noteId),
          onDeleteForever: () => _deleteForever(context, noteId),
        );
      },
    );
  }
}
